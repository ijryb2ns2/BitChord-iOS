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
        guard let page = await Self.artistPageUrl(name: artistName) else { return nil }
        guard let json = await Self.serializedServerData(at: page) else { return nil }
        return Self.parse(json)
    }

    // MARK: - Apple Music page, by name

    private static func artistPageUrl(name: String) async -> URL? {
        var components = URLComponents(string: "https://itunes.apple.com/search")
        components?.queryItems = [
            URLQueryItem(name: "term", value: name),
            URLQueryItem(name: "entity", value: "musicArtist"),
            URLQueryItem(name: "limit", value: "5"),
        ]
        guard let url = components?.url,
              let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }

        struct Hit: Decodable {
            var artistName: String
            var artistLinkUrl: String
        }
        struct Reply: Decodable {
            var results: [Hit]
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data),
              let hit = reply.results.first(where: { normalized($0.artistName) == normalized(name) }),
              // The link carries the artist's slug; the bare id answers with a redirect to it.
              let page = URL(string: hit.artistLinkUrl.components(separatedBy: "?").first ?? hit.artistLinkUrl)
        else { return nil }
        return page
    }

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
        return url
            .replacingOccurrences(of: "{w}", with: String(Int(targetWidth.rounded())))
            .replacingOccurrences(of: "{h}", with: String(Int(targetHeight.rounded())))
            .replacingOccurrences(of: "{c}", with: "bb")
            .replacingOccurrences(of: "{f}", with: format)
    }

    /// Apple names its colours as six hex digits with no prefix.
    private static func hex(_ value: Any?) -> String? {
        guard let text = value as? String, text.count == 6 else { return nil }
        return "#" + text.lowercased()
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
