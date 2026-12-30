import Foundation

/// A release's editorial blurb as Apple Music writes it.
///
/// YouTube Music only puts a description on some releases, so an album that has one on Apple's
/// store arrives with an empty About block here. The desktop build reads its blurb off YouTube
/// Music's own header; this reads Apple's `editorialNotes` as the second source, the way the
/// artist pages already take Apple's lettering and hero art when YouTube has none.
///
/// Three steps, all account-free: the artist's Apple id comes from iTunes' artist search, that id
/// lists every release the artist has with one lookup, and the catalogue API answers the matched
/// release with `editorialNotes.standard` (falling back to `short`). Answers are cached per album,
/// misses too, so a page reopens instantly.
///
/// Searching for "artist album" in one go is what left the About blocks empty in practice: iTunes'
/// search answers a handful of rows ordered by its own relevance, and a new release — a mixtape
/// whose title only the artist's own page lists — simply is not among them. The artist lookup is
/// the artist's whole shelf, so the release is found by its own name instead of by search luck. A
/// title can also be listed several times (a re-issue beside the original, each with its own id),
/// and only one of those carries notes: each candidate is asked until one answers.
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
        let candidates = await Self.candidates(album: album, artist: artist)
        guard !candidates.isEmpty, let token = await AppleWebToken.shared.value() else { return nil }
        for candidate in candidates.prefix(4) {
            if let notes = await Self.notes(id: candidate.id, storefront: candidate.storefront, token: token) {
                return notes
            }
        }
        return nil
    }

    /// `amp-api`'s own answer for one release id, in the storefront it was listed under first and
    /// then in the US one: a release can be carried in one store and not the other.
    private static func notes(id: String, storefront: String, token: String) async -> String? {
        for face in storefront == "us" ? [storefront] : [storefront, "us"] {
            guard var components = URLComponents(string: "https://amp-api.music.apple.com/v1/catalog/\(face)/albums/\(id)") else { continue }
            components.queryItems = [URLQueryItem(name: "extend", value: "editorialNotes")]
            guard let url = components.url else { continue }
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
                  let notes = attributes["editorialNotes"] as? [String: Any] else { continue }
            // `standard` is the full blurb; `short` is Apple's one-liner for releases it summarised.
            for key in ["standard", "short"] {
                guard let text = notes[key] as? String else { continue }
                let cleaned = plain(text)
                if !cleaned.isEmpty { return cleaned }
            }
        }
        return nil
    }

    struct AlbumHit: Sendable {
        var id: String
        var storefront: String
        var name: String
        var artist: String
        var trackCount: Int
    }

    /// The releases worth asking, in the order worth asking them.
    ///
    /// The artist's own shelf first (one lookup, every release, the right ids). Failing that, iTunes'
    /// album search on the title; the single-row-per-release shape it returns is what it can give.
    static func candidates(album: String, artist: String) async -> [AlbumHit] {
        var hits: [AlbumHit] = []
        if let artistId = await artistId(named: artist) {
            for storefront in storefronts {
                hits += await shelf(artistId: artistId, storefront: storefront)
            }
        }
        if hits.isEmpty {
            hits = await searchHits(album: album, artist: artist)
        }
        return rank(hits, album: album, artist: artist)
    }

    /// Which store to ask: the device's own, so the blurb arrives in the listener's language, and
    /// the US one behind it as a safety net.
    static var storefronts: [String] {
        let region = Locale.current.region?.identifier.lowercased() ?? "us"
        return region == "us" ? ["us"] : [region, "us"]
    }

    /// iTunes' artist search, held to the row whose name matches: "Doja Cat" also returns
    /// "Doja Kittenz", and their shelves are not this album's.
    static func artistId(named artist: String) async -> String? {
        let primary = primaryArtist(artist)
        guard !primary.isEmpty, var components = URLComponents(string: "https://itunes.apple.com/search") else { return nil }
        components.queryItems = [
            URLQueryItem(name: "term", value: primary),
            URLQueryItem(name: "entity", value: "musicArtist"),
            URLQueryItem(name: "limit", value: "5"),
        ]
        guard let url = components.url, let rows = await rows(url) else { return nil }
        let wanted = normalize(primary)
        if let exact = rows.first(where: { normalize($0["artistName"] as? String ?? "") == wanted }),
           let id = exact["artistId"].map({ String(describing: $0) }) {
            return id
        }
        return rows.first { row in
            let text = normalize(row["artistName"] as? String ?? "")
            return !text.isEmpty && (text.contains(wanted) || wanted.contains(text))
        }.flatMap { $0["artistId"].map { String(describing: $0) } }
    }

    /// Every release on an artist's shelf, as one lookup.
    private static func shelf(artistId: String, storefront: String) async -> [AlbumHit] {
        guard var components = URLComponents(string: "https://itunes.apple.com/lookup") else { return [] }
        components.queryItems = [
            URLQueryItem(name: "id", value: artistId),
            URLQueryItem(name: "entity", value: "album"),
            URLQueryItem(name: "limit", value: "200"),
            URLQueryItem(name: "country", value: storefront),
        ]
        guard let url = components.url, let rows = await rows(url) else { return [] }
        return rows.compactMap { row in
            guard row["wrapperType"] as? String == "collection",
                  let id = row["collectionId"].map({ String(describing: $0) }),
                  let name = row["collectionName"] as? String else { return nil }
            return AlbumHit(id: id, storefront: storefront, name: name,
                            artist: row["artistName"] as? String ?? "",
                            trackCount: (row["trackCount"] as? NSNumber)?.intValue ?? 0)
        }
    }

    /// iTunes' album search, for an artist whose id the artist search did not find.
    private static func searchHits(album: String, artist: String) async -> [AlbumHit] {
        guard var components = URLComponents(string: "https://itunes.apple.com/search") else { return [] }
        components.queryItems = [
            URLQueryItem(name: "term", value: "\(primaryArtist(artist)) \(album)".trimmingCharacters(in: .whitespacesAndNewlines)),
            URLQueryItem(name: "entity", value: "album"),
            URLQueryItem(name: "limit", value: "25"),
        ]
        guard let url = components.url, let rows = await rows(url) else { return [] }
        return rows.compactMap { row in
            guard let id = row["collectionId"].map({ String(describing: $0) }),
                  let name = row["collectionName"] as? String else { return nil }
            return AlbumHit(id: id, storefront: (row["country"] as? String)?.lowercased() ?? "us",
                            name: name, artist: row["artistName"] as? String ?? "",
                            trackCount: (row["trackCount"] as? NSNumber)?.intValue ?? 0)
        }
    }

    private static func rows(_ url: URL) async -> [[String: Any]]? {
        var request = URLRequest(url: url)
        request.setValue(AppleArtistArtLoader.browserAgent, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 10
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return root["results"] as? [[String: Any]]
    }

    /// Releases of the same name — a deluxe beside the original beside a re-issue — ordered by how
    /// close the title is and then by how much they carry, which puts the full release first.
    static func rank(_ hits: [AlbumHit], album: String, artist: String) -> [AlbumHit] {
        let wantedAlbum = normalize(album)
        let wantedArtist = normalize(primaryArtist(artist))
        let scored = hits.compactMap { hit -> (AlbumHit, Int)? in
            let title = normalize(hit.name)
            let titleScore: Int
            if title == wantedAlbum { titleScore = 3 } else if title.contains(wantedAlbum) || wantedAlbum.contains(title) { titleScore = 2 } else { return nil }
            let by = normalize(hit.artist)
            let artistScore = by == wantedArtist ? 1 : (by.contains(wantedArtist) || wantedArtist.contains(by) ? 1 : 0)
            return (hit, titleScore * 2 + artistScore)
        }
        return scored
            .sorted { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                if lhs.0.trackCount != rhs.0.trackCount { return lhs.0.trackCount > rhs.0.trackCount }
                return false
            }
            .map(\.0)
    }

    /// The first name in a credit, before the features: an album's row often bills everyone on it.
    static func primaryArtist(_ artist: String) -> String {
        let separators = [" & ", ", ", " × ", " x ", " feat", " featuring", " with "]
        var name = artist
        for separator in separators {
            if let range = name.range(of: separator, options: .caseInsensitive) {
                name = String(name[..<range.lowerBound])
            }
        }
        return name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func key(album: String, artist: String) -> String {
        "\(normalize(artist))|\(normalize(album))"
    }

    /// Apple writes its blurbs with a little markup (`<i>SOS</i>`, `<br>`); a plain paragraph is
    /// what the About block draws.
    static func plain(_ text: String) -> String {
        var out = text.replacingOccurrences(of: "<br[^>]*>", with: "\n", options: .regularExpression)
        out = out.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let entities = ["&amp;": "&", "&quot;": "\"", "&#x27;": "'", "&apos;": "'",
                        "&lt;": "<", "&gt;": ">", "&nbsp;": " ", "&#39;": "'"]
        for (from, to) in entities { out = out.replacingOccurrences(of: from, with: to) }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Lowercased, punctuation dropped, and the words Apple adds but YouTube doesn't ("Deluxe
    /// Version", "Remastered", "- Single") removed — those mark the same release, not a different one.
    static func normalize(_ text: String) -> String {
        let lowered = text.lowercased()
        let words = lowered.split { !$0.isLetter && !$0.isNumber }
        let filler: Set<String> = ["deluxe", "edition", "version", "remaster", "remastered", "expanded",
                                   "bonus", "single", "ep", "explicit", "the"]
        return words.filter { !filler.contains(String($0)) }.joined(separator: " ")
    }
}
