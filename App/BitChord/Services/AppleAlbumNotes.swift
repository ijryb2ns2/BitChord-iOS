import Foundation

/// A release's editorial blurb as Apple Music writes it.
///
/// YouTube Music only puts a description on some releases, so an album that has one on Apple's
/// store arrives with an empty About block here. The desktop build reads its blurb off YouTube
/// Music's own header; this reads Apple's `editorialNotes` as the second source, the way the
/// artist pages already take Apple's lettering and hero art when YouTube has none.
///
/// Two steps, both account-free: iTunes' search finds the release's Apple id by name and artist,
/// then the catalogue API answers that id with `editorialNotes.standard` (falling back to
/// `short`). Answers are cached per album, misses too, so a page reopens instantly.
@MainActor
final class AppleAlbumNotesLoader {
    static let shared = AppleAlbumNotesLoader()

    private var cache: [String: String] = [:]
    /// Albums Apple answered nothing for, kept apart from nil values: a dictionary can't hold one.
    private var misses: Set<String> = []
    private var running: [String: Task<String?, Never>] = [:]

    /// The blurb for `album` by `artist`, or nil when Apple has none (or the album isn't Apple's).
    func notes(album: String, artist: String) async -> String? {
        let key = Self.key(album: album, artist: artist)
        guard !key.isEmpty else { return nil }
        if let cached = cache[key] { return cached }
        if misses.contains(key) { return nil }
        if let inFlight = running[key] { return await inFlight.value }
        let task = Task { await self.fetch(album: album, artist: artist) }
        running[key] = task
        let value = await task.value
        running[key] = nil
        if let value { cache[key] = value } else { misses.insert(key) }
        return value
    }

    private func fetch(album: String, artist: String) async -> String? {
        guard let hit = await Self.searchAlbum(album: album, artist: artist) else { return nil }
        guard let token = await AppleWebToken.shared.value(),
              var components = URLComponents(string: "https://amp-api.music.apple.com/v1/catalog/\(hit.storefront)/albums/\(hit.id)") else {
            return nil
        }
        components.queryItems = [URLQueryItem(name: "extend", value: "editorialNotes")]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        request.setValue(AppleArtistArtLoader.browserAgent, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 12
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = (root["data"] as? [[String: Any]])?.first,
              let attributes = first["attributes"] as? [String: Any],
              let notes = attributes["editorialNotes"] as? [String: Any] else { return nil }
        // `standard` is the full blurb; `short` is Apple's one-liner for releases it summarised.
        for key in ["standard", "short"] {
            guard let text = notes[key] as? String else { continue }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    struct AlbumHit: Sendable {
        var id: String
        var storefront: String
        var name: String
        var artist: String
    }

    /// iTunes' catalogue search, held to the album whose name and artist both match: a search for
    /// "SOS" alone returns every reissue of it, and the wrong one's blurb is worse than none.
    static func searchAlbum(album: String, artist: String) async -> AlbumHit? {
        let term = "\(artist) \(album)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, var components = URLComponents(string: "https://itunes.apple.com/search") else { return nil }
        components.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "entity", value: "album"),
            URLQueryItem(name: "limit", value: "8"),
        ]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue(AppleArtistArtLoader.browserAgent, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 10
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = root["results"] as? [[String: Any]] else { return nil }
        let wantedAlbum = normalize(album)
        let wantedArtist = normalize(artist)
        let hits = results.compactMap { row -> AlbumHit? in
            guard let id = row["collectionId"].map({ String(describing: $0) }),
                  let name = row["collectionName"] as? String,
                  let by = row["artistName"] as? String else { return nil }
            return AlbumHit(id: id, storefront: (row["country"] as? String)?.lowercased() ?? "us",
                            name: name, artist: by)
        }
        if let exact = hits.first(where: { normalize($0.name) == wantedAlbum && normalize($0.artist).contains(wantedArtist) }) {
            return exact
        }
        return hits.first { normalize($0.name).contains(wantedAlbum) && normalize($0.artist).contains(wantedArtist) }
    }

    static func key(album: String, artist: String) -> String {
        "\(normalize(artist))|\(normalize(album))"
    }

    /// Lowercased, punctuation dropped, and the words Apple adds but YouTube doesn't ("Deluxe
    /// Version", "Remastered") removed — those mark the same release, not a different one.
    static func normalize(_ text: String) -> String {
        let lowered = text.lowercased()
        let words = lowered.split { !$0.isLetter && !$0.isNumber }
        let filler: Set<String> = ["deluxe", "edition", "version", "remaster", "remastered", "expanded", "bonus"]
        return words.filter { !filler.contains(String($0)) }.joined(separator: " ")
    }
}
