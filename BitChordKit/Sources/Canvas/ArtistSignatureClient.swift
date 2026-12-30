import Foundation

/// A handwritten signature for an artist, as a remote image strip.
///
/// The data is not bundled and not a font: Android reads it from a self-hosted
/// [artist-signature](https://github.com/itsmeadarsh2008/artist-signature) service the listener
/// configures, `GET {base}/v1/signatures?artist=<name>`, whose response is `signatures[]` of
/// `asset.url` / `url` entries. That is why this client takes a base URL rather than shipping
/// ink: without one there is nothing to draw, and nothing pretends otherwise.
public struct ArtistSignature: Sendable, Hashable {
    public var imageURL: URL
    /// width over height, for sizing the strip without decoding it first.
    public var aspect: Double
    /// Lowercased asset format (`png`, `svg`, …), empty when the server did not say.
    public var format: String

    public init(imageURL: URL, aspect: Double, format: String) {
        self.imageURL = imageURL
        self.aspect = aspect
        self.format = format
    }

    /// Whether SwiftUI can draw it. `AsyncImage` has no SVG support, so an SVG-only signature is
    /// reported as undrawable rather than shown as an empty box.
    public var isDrawable: Bool { format != "svg" && !imageURL.pathExtension.lowercased().hasSuffix("svg") }
}

/// Name-keyed lookup against the configured service, with a small in-memory cache.
///
/// Never throws, and `nil` means "nothing known" — the same answer for "not looked up yet" and
/// "this artist has none", because a header deciding what to draw first treats them alike
/// (Android's `ArtistSignatureRepository`).
public actor ArtistSignatureClient {
    /// Base URLs longer than this are a paste accident, not a host.
    public static let maxBaseURLLength = 500
    static let cacheSize = 64

    private struct Entry { let signature: ArtistSignature? }
    private var cache: [String: Entry] = [:]
    private var order: [String] = []
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// Trimmed, without a trailing slash, capped. Empty when blank.
    public static func normalize(_ raw: String) -> String {
        String(raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .suffix(maxBaseURLLength))
    }

    public static func isValid(_ raw: String) -> Bool {
        let base = normalize(raw)
        guard let url = URL(string: base) else { return false }
        return url.scheme == "http" || url.scheme == "https"
    }

    /// The base in force, or nil when the provider is off or unconfigured.
    public static func effectiveBase(enabled: Bool, raw: String) -> String? {
        guard enabled, isValid(raw) else { return nil }
        return normalize(raw)
    }

    public func cached(artistName: String, base: String?) -> ArtistSignature? {
        guard let base, !base.isEmpty, let key = key(artistName, base) else { return nil }
        return cache[key]?.signature
    }

    /// The best signature for `artistName`, or nil. Never throws.
    public func signature(for artistName: String, base: String?) async -> ArtistSignature? {
        guard let base, !base.isEmpty, let key = key(artistName, base) else { return nil }
        if let hit = cache[key] {
            touch(key)
            return hit.signature
        }
        let signature = await lookup(artistName, base: base)
        store(Entry(signature: signature), at: key)
        return signature
    }

    /// `true` when `GET {base}/v1/health` answers 2xx. Never throws.
    public func checkHealth(base raw: String) async -> Bool {
        guard Self.isValid(raw), let url = URL(string: Self.normalize(raw) + "/v1/health") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        guard let (_, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return false }
        return (200..<300).contains(http.statusCode)
    }

    /// Forgotten after the base URL changes: one host's answers say nothing about another's.
    public func clear() {
        cache.removeAll()
        order.removeAll()
    }

    // MARK: - Wire

    private func key(_ artistName: String, _ base: String) -> String? {
        let name = artistName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return name.isEmpty ? nil : "\(base)\n\(name)"
    }

    private func lookup(_ artistName: String, base: String) async -> ArtistSignature? {
        guard var components = URLComponents(string: base + "/v1/signatures") else { return nil }
        components.queryItems = [URLQueryItem(name: "artist", value: artistName)]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        return Self.parse(data)
    }

    /// Tolerant of both documented shapes and of a `matches[]` answer (an ambiguous name, which
    /// must read as "none" rather than as the first guess).
    static func parse(_ data: Data) -> ArtistSignature? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if root["signatures"] == nil, root["matches"] != nil { return nil }
        guard let signatures = root["signatures"] as? [[String: Any]] else { return nil }
        var best: ArtistSignature?
        var bestScore = Int.min
        var bestArea: Double = -1
        for entry in signatures {
            let asset = entry["asset"] as? [String: Any]
            let urlText = (asset?["url"] as? String)
                ?? (entry["url"] as? String)
                ?? (entry["original_url"] as? String)
            guard let urlText, let url = URL(string: urlText),
                  url.scheme?.hasPrefix("http") == true else { continue }
            let format = ((asset?["format"] as? String) ?? (entry["format"] as? String) ?? "").lowercased()
            let aspect = (entry["aspect"] as? Double) ?? Double(entry["aspect"] as? Int ?? 0)
            let width = (entry["width"] as? Double) ?? 0
            let height = (entry["height"] as? Double) ?? 0
            // The server's own `best()` order, so two clients pick the same strip: the raster one
            // first (SwiftUI cannot draw SVG), then the panoramic one, then the larger canvas.
            var score = 0
            if format != "svg" { score += 4 }
            if aspect >= 2 { score += 2 }
            let area = width * height
            if score > bestScore || (score == bestScore && area > bestArea) {
                bestScore = score
                bestArea = area
                best = ArtistSignature(imageURL: url, aspect: aspect > 0 ? aspect : 4, format: format)
            }
        }
        return best
    }

    // MARK: - Cache

    private func store(_ entry: Entry, at key: String) {
        if cache[key] == nil { order.append(key) }
        cache[key] = entry
        while order.count > Self.cacheSize {
            let oldest = order.removeFirst()
            cache[oldest] = nil
        }
    }

    private func touch(_ key: String) {
        order.removeAll { $0 == key }
        order.append(key)
    }
}
