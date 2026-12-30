import AVFoundation
import Foundation
import SwiftUI
import UIKit
import WebKit

/// An artist's Apple Music header: the Mac/Apple TV picture, the transparent title artwork Apple
/// draws over it, and the HLS loop the header animates with.
///
/// The desktop build reads this out of `music.apple.com`'s own artist page — the
/// `serialized-server-data` header carries `artistLogo.dictionary` and `wideVideoArtwork` — and gets
/// it without any token because its requests run inside the browser's extension, where Apple serves
/// the page as it serves a browser. There is no extension on iOS, so the same page is read by the
/// `WKWebView` below, which *is* a browser and needs nothing signed in either; Apple answers a plain
/// `URLSession` with its 2 MB web-player shell instead.
struct AppleArtistArt: Hashable, Sendable {
    /// The hero photograph, filled to `heroAspect`.
    var heroUrl: String
    var heroAspect: Double
    /// A transparent PNG title logo, when the artist has one. Most do not.
    var logoUrl: String?
    var logoAspect: Double
    /// The looping header clip, as an HLS `.m3u8`.
    var motionUrl: String?
    /// Apple's own colour for the artwork, page tint material.
    var background: String
    /// The colour Apple fills the artist's Play button with, when it names one.
    var keyColor: String?
}

/// Fetches and caches ``AppleArtistArt`` per artist name.
///
///
/// Two network steps: iTunes' search finds the artist's Apple Music page by exact name, then a
/// throwaway `WKWebView` loads that page and hands back its hydration JSON. Nothing here is
/// account-bound.
@MainActor
final class AppleArtistArtLoader {
    static let shared = AppleArtistArtLoader()

    private var cache: [String: AppleArtistArt] = [:]
    private var running: [String: Task<AppleArtistArt?, Never>] = [:]

    func art(for artistName: String) async -> AppleArtistArt? {
        let key = Self.normalized(artistName)
        guard !key.isEmpty else { return nil }
        if let cached = cache[key] { return cached }
        if let inFlight = running[key] { return await inFlight.value }

        let task = Task { await self.fetch(artistName: artistName) }
        running[key] = task
        let value = await task.value
        running[key] = nil
        if let value { cache[key] = value }
        return value
    }

    private func fetch(artistName: String) async -> AppleArtistArt? {
        guard let hit = await Self.searchArtist(name: artistName) else { return nil }
        // The catalogue API first: it answers with the editorial video and the trimmed logo in one
        // short JSON reply, and it doesn't depend on a page hydrating itself in a web view. That
        // was the failure: `music.apple.com` served a Safari agent its ~2 MB web-player shell, the
        // shell carries a `serialized-server-data` tag with no artist in it, and the reader took
        // that at `didFinish` — before the page's own JavaScript had fetched anything. So the artist
        // fell back to a photograph and a line of text, with no lettering and no loop.
        if let token = await AppleWebToken.shared.value(),
           let art = await Self.catalogArtist(id: hit.id, storefront: hit.storefront, token: token) {
            return art
        }
        // The page, as a browser hydrates it: slower, and it may still be the shell, but it is the
        // other place Apple puts the logo.
        guard let page = URL(string: hit.pageUrl) else { return nil }
        guard let json = await Self.serializedServerData(at: page) else { return nil }
        return Self.parse(json)
    }

    struct ArtistHit: Sendable {
        var id: String
        var storefront: String
        var pageUrl: String
    }

    /// iTunes' search, matched on the name exactly: the catalogue id and the page it links to.
    static func searchArtist(name: String) async -> ArtistHit? {
        var components = URLComponents(string: "https://itunes.apple.com/search")
        components?.queryItems = [
            URLQueryItem(name: "term", value: name),
            URLQueryItem(name: "entity", value: "musicArtist"),
            URLQueryItem(name: "limit", value: "5"),
        ]
        guard let url = components?.url,
              let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }

        struct Hit: Decodable {
            var artistId: Int?
            var artistName: String
            var artistLinkUrl: String
        }
        struct Reply: Decodable {
            var results: [Hit]
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data),
              let hit = reply.results.first(where: { normalized($0.artistName) == normalized(name) }),
              let id = hit.artistId.map(String.init) ?? linkId(hit.artistLinkUrl)
        else { return nil }
        // `https://music.apple.com/us/artist/slug/979458609?uo=4` — the storefront is the path's
        // first segment, and the slug is dropped: the bare id answers with a redirect to it.
        let path = URL(string: hit.artistLinkUrl)?.pathComponents ?? []
        let storefront = path.count > 1 ? path[1] : "us"
        let pageUrl = hit.artistLinkUrl.components(separatedBy: "?").first ?? hit.artistLinkUrl
        return ArtistHit(id: id, storefront: storefront, pageUrl: pageUrl)
    }

    private static func linkId(_ link: String) -> String? {
        URL(string: link)?.lastPathComponent
    }

    // MARK: - The catalogue API

    /// `amp-api.music.apple.com` with the public web token the site's own JavaScript carries.
    /// Answers `editorialVideo` (`motionArtistFullscreen16x9`'s `.m3u8` and its preview still) and
    /// `editorialArtwork` (`musicContentColorLogoTrimmed`, a transparent PNG).
    static func catalogArtist(id: String, storefront: String, token: String) async -> AppleArtistArt? {
        var components = URLComponents(string: "https://amp-api.music.apple.com/v1/catalog/\(storefront)/artists/\(id)")
        components?.queryItems = [URLQueryItem(name: "extend", value: "editorialArtwork,editorialVideo")]
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        request.setValue(browserAgent, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 12
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = (root["data"] as? [[String: Any]])?.first,
              let attributes = first["attributes"] as? [String: Any] else { return nil }
        return art(fromCatalog: attributes)
    }

    /// The catalogue reply, read the way the desktop's `parseCatalogArtist` reads it.
    static func art(fromCatalog attributes: [String: Any]) -> AppleArtistArt? {
        let artwork = attributes["artwork"] as? [String: Any]
        let editorialArtwork = attributes["editorialArtwork"] as? [String: Any]
        let logo = editorialArtwork?["musicContentColorLogoTrimmed"] as? [String: Any]
        let editorialVideo = attributes["editorialVideo"] as? [String: Any]

        // Wide first: the Mac/TV header is 16:9, and the square is what a phone gets.
        var motionUrl: String?
        var preview: [String: Any]?
        for key in ["motionArtistFullscreen16x9", "motionArtistWide16x9", "motionArtistSquare1x1", "motionArtistSquare"] {
            guard let asset = editorialVideo?[key] as? [String: Any] else { continue }
            guard let video = asset["video"] as? String, video.hasPrefix("http") else { continue }
            motionUrl = video
            preview = asset["previewFrame"] as? [String: Any]
            break
        }

        // The video's own still, then Apple's editorial backdrop, then the square portrait: the
        // first two are the photo the artist's page is laid out over.
        let backdrop = editorialArtwork?["centeredFullscreenBackground"] as? [String: Any]
        guard let hero = preview ?? backdrop ?? artwork,
              let heroUrl = filled(hero["url"], maxWidth: 4320, format: "jpg", dictionaries: [hero])
        else { return nil }

        let logoUrl = logo.flatMap { filled($0["url"], maxWidth: 1200, format: "png", dictionaries: [$0]) }
        let logoAspect: Double = {
            guard let logo, let w = number(logo["width"]), let h = number(logo["height"]), w > 0, h > 0 else { return 1 }
            return w / h
        }()
        let background = hex(preview?["bgColor"]) ?? hex(hero["bgColor"]) ?? "#000000"
        let accent = hex(preview?["textColor1"]) ?? hex(logo?["textColor1"]) ?? hex(hero["textColor1"]) ?? background

        return AppleArtistArt(
            heroUrl: heroUrl,
            heroAspect: 1165.0 / 604.0,
            logoUrl: logoUrl,
            logoAspect: logoAspect,
            motionUrl: motionUrl,
            background: background,
            keyColor: accent
        )
    }

    static let browserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    // MARK: - Apple Music page, by name

    /// Case, accents and punctuation are not what makes two names different.
    static func normalized(_ name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        return folded.unicodeScalars.reduce(into: "") { kept, scalar in
            if CharacterSet.alphanumerics.contains(scalar) { kept.unicodeScalars.append(scalar) }
        }
    }

    // MARK: - The page's hydration JSON

    private static func serializedServerData(at url: URL) async -> String? {
        await withCheckedContinuation { continuation in
            let reader = ApplePageReader(url: url, continuation: continuation)
            reader.start()
        }
    }

    // MARK: - Reading the header

    static func parse(_ json: String) -> AppleArtistArt? {
        guard let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data),
              let header = findHeader(root) else { return nil }

        let logo = (header["artistLogo"] as? [String: Any])?["dictionary"] as? [String: Any]
        let artwork = (header["artwork"] as? [String: Any])?["dictionary"] as? [String: Any]
        let backdrop = (header["colorBackdropArtwork"] as? [String: Any])?["dictionary"] as? [String: Any]
        guard let hero = artwork ?? backdrop,
              let heroUrl = filled(hero["url"], maxWidth: 4320, format: "jpg", dictionaries: [hero])
        else { return nil }

        var video: [String: Any] = [:]
        if let square = (header["videoArtwork"] as? [String: Any])?["dictionary"] as? [String: Any] {
            video.merge(square) { _, new in new }
        }
        if let wide = (header["wideVideoArtwork"] as? [String: Any])?["dictionary"] as? [String: Any] {
            video.merge(wide) { _, new in new }
        }

        let motionKeys = [
            "motionArtistWide16x9", "motionArtistFullscreen16x9", "motionDetailWide", "motionArtistWide",
            "motionArtistSquare1x1", "motionSquareVideo1x1", "motionDetailSquare", "motionDetailTall",
        ]
        var motionUrl: String?
        var preview: [String: Any]?
        for key in motionKeys {
            guard let asset = video[key] as? [String: Any] else { continue }
            for field in ["video", "videoUrl", "hlsUrl", "url"] {
                if let value = asset[field] as? String, value.hasPrefix("http") {
                    motionUrl = value
                    preview = asset["previewFrame"] as? [String: Any]
                    break
                }
            }
            if motionUrl != nil { break }
        }

        let logoUrl = logo.flatMap { filled($0["url"], maxWidth: 2400, format: "png", dictionaries: [$0]) }
        let logoAspect: Double = {
            guard let logo, let w = number(logo["width"]), let h = number(logo["height"]), w > 0, h > 0 else { return 1 }
            return w / h
        }()
        let background = hex(preview?["bgColor"]) ?? hex(hero["bgColor"]) ?? "#000000"
        let accent = hex(preview?["textColor1"]) ?? hex(hero["textColor1"]) ?? background
        let heroAspect: Double = {
            guard let w = number(hero["width"]), let h = number(hero["height"]), w > 0, h > 0 else { return 1165.0 / 604.0 }
            return w / h
        }()

        return AppleArtistArt(
            heroUrl: heroUrl,
            heroAspect: heroAspect,
            logoUrl: logoUrl,
            logoAspect: logoAspect,
            motionUrl: motionUrl,
            background: background,
            keyColor: hex(header["keyColor"]) ?? accent
        )
    }

    /// The first object anywhere under the page data that has an `artistLogo` key.
    private static func findHeader(_ node: Any) -> [String: Any]? {
        if let list = node as? [Any] {
            for child in list {
                if let found = findHeader(child) { return found }
            }
            return nil
        }
        guard let object = node as? [String: Any] else { return nil }
        if object["artistLogo"] != nil { return object }
        for child in object.values {
            if let found = findHeader(child) { return found }
        }
        return nil
    }

    private static func number(_ value: Any?) -> Double? {
        if let double = value as? Double { return double }
        if let int = value as? Int { return Double(int) }
        if let number = value as? NSNumber { return number.doubleValue }
        return nil
    }

    /// Fills Apple's `{w}x{h}{c}.{f}` template at the width its own record names, capped.
    private static func filled(_ template: Any?, maxWidth: Double, format: String,
                               dictionaries: [[String: Any]]) -> String? {
        guard let url = template as? String, url.contains("{w}") else { return nil }
        let width = dictionaries.compactMap { number($0["width"]) }.first ?? maxWidth
        let height = dictionaries.compactMap { number($0["height"]) }.first
        let targetWidth = min(width, maxWidth)
        let targetHeight = height.map { $0 * targetWidth / max(width, 1) } ?? targetWidth
        var resolved = url
            .replacingOccurrences(of: "{w}", with: String(Int(targetWidth.rounded())))
            .replacingOccurrences(of: "{h}", with: String(Int(targetHeight.rounded())))
            .replacingOccurrences(of: "{c}", with: "bb")
            .replacingOccurrences(of: "{f}", with: format)
        // Apple writes the extension into the template rather than as `{f}`: `.../{w}x{h}bb.jpg`.
        // Asking for a png therefore means swapping the suffix, and a png is the only form of the
        // logo that keeps its transparency — the jpg came back on an opaque white card.
        if format == "png", resolved.hasSuffix(".jpg") {
            resolved.removeLast(4)
            resolved += ".png"
        }
        return resolved
    }

    /// Apple names its colours as six hex digits with no prefix.
    private static func hex(_ value: Any?) -> String? {
        guard let text = value as? String, text.count == 6 else { return nil }
        return "#" + text.lowercased()
    }
}

/// The public web token `music.apple.com` hands its own JavaScript, and which it accepts at
/// `amp-api.music.apple.com`. Nothing account-bound: the desktop's `webToken.ts` scrapes the same
/// two strings out of the same two files.
actor AppleWebToken {
    static let shared = AppleWebToken()
    private var cached: String?
    private var inFlight: Task<String?, Never>?

    func value() async -> String? {
        if let cached { return cached }
        if let inFlight { return await inFlight.value }
        let task = Task { await AppleWebToken.fetch() }
        inFlight = task
        let token = await task.value
        inFlight = nil
        if let token { cached = token }
        return token
    }

    private static func fetch() async -> String? {
        guard let page = URL(string: "https://music.apple.com/us/new"),
              let html = try? await text(page),
              let asset = firstMatch("assets/index~[A-Za-z0-9_~.-]+\\.js", in: html),
              let script = URL(string: "https://music.apple.com/" + asset),
              let js = try? await text(script) else { return nil }
        return token(in: js)
    }

    private static func text(_ url: URL) async throws -> String {
        var request = URLRequest(url: url)
        request.setValue(AppleArtistArtLoader.browserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 20
        let (data, _) = try await URLSession.shared.data(for: request)
        return String(decoding: data, as: UTF8.self)
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        matches(pattern, in: text, limit: 1).first
    }

    private static func matches(_ pattern: String, in text: String, limit: Int) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).prefix(limit).compactMap {
            Range($0.range, in: text).map { String(text[$0]) }
        }
    }

    /// The site's own token, picked out of a 3 MB bundle: several JWTs live there, and only the
    /// one whose issuer is `AMPWebPlay` is the catalogue's.
    static func token(in js: String) -> String? {
        let candidates = matches("eyJ[A-Za-z0-9_.-]{120,}", in: js, limit: 24)
        for candidate in candidates {
            let parts = candidate.split(separator: ".")
            guard parts.count >= 2 else { continue }
            var payload = String(parts[1])
                .replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/")
            while payload.count % 4 != 0 { payload += "=" }
            guard let data = Data(base64Encoded: payload),
                  let decoded = String(data: data, encoding: .utf8),
                  decoded.contains("AMPWebPlay") else { continue }
            return candidate
        }
        return nil
    }
}

/// One page read: a `WKWebView` that loads the artist's page and hands back the contents of its
/// `serialized-server-data` script tag. Held by ``AppleArtistArtLoader``'s active list for the
/// length of the read, because a navigation delegate is a weak reference.
@MainActor
final class ApplePageReader: NSObject, WKNavigationDelegate {
    private static var active: [ApplePageReader] = []

    private let url: URL
    private var continuation: CheckedContinuation<String?, Never>?
    private var webView: WKWebView?
    private var timeout: Task<Void, Never>?
    private var finished = false

    init(url: URL, continuation: CheckedContinuation<String?, Never>) {
        self.url = url
        self.continuation = continuation
    }

    func start() {
        Self.active.append(self)
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        webView.navigationDelegate = self
        // Apple only answers a browser's own user agent with the hydration page.
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
        webView.load(URLRequest(url: url))
        self.webView = webView
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            self?.finish(nil)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let script = """
        (() => { const tag = document.getElementById('serialized-server-data'); return tag ? tag.textContent : null; })()
        """
        webView.evaluateJavaScript(script) { [weak self] value, _ in
            Task { @MainActor in self?.finish(value as? String) }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.finish(nil) }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.finish(nil) }
    }

    private func finish(_ value: String?) {
        guard !finished else { return }
        finished = true
        timeout?.cancel()
        timeout = nil
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView = nil
        continuation?.resume(returning: value)
        continuation = nil
        Self.active.removeAll { $0 === self }
    }
}

/// Apple's artist header loop, played muted and on repeat behind the hero.
struct AppleArtistHeroVideo: UIViewRepresentable {
    let url: URL

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    final class Coordinator {
        var looper: AVPlayerLooper?
        var player: AVQueuePlayer?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.backgroundColor = .clear
        view.playerLayer.videoGravity = .resizeAspectFill
        let player = AVQueuePlayer()
        player.isMuted = true
        let looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        context.coordinator.player = player
        context.coordinator.looper = looper
        view.playerLayer.player = player
        player.play()
        return view
    }

    func updateUIView(_ uiView: PlayerView, context: Context) {}

    static func dismantleUIView(_ uiView: PlayerView, coordinator: Coordinator) {
        coordinator.player?.pause()
        coordinator.player?.removeAllItems()
        coordinator.looper?.disableLooping()
        coordinator.player = nil
        coordinator.looper = nil
    }
}
