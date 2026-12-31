import Foundation
import BitChordCore

// Ports data/YtMusicRepository.kt.

/// Finds a track's other version — the catalogue audio of a music video, or the video of a catalogue
/// track — among search candidates.
///
/// Android does this with `TrackMatcher` from the Sources module; InnerTube can't depend on that
/// module, so the app passes its matcher in.
public protocol SongVersionMatching: Sendable {
    /// The search queries to try, most specific first.
    func searchQueries(for song: Song) -> [String]
    /// The candidate that is really `song` (same recording), or nil.
    func bestMatch(among candidates: [Song], for song: Song) -> Song?
    /// The official catalogue audio for a music video when only runtime disagrees (videos carry
    /// visual intros and outros), or nil.
    func bestOfficialAudio(forVideo song: Song, among candidates: [Song]) -> Song?
}

extension SongVersionMatching {
    public func bestOfficialAudio(forVideo song: Song, among candidates: [Song]) -> Song? { nil }
}

/// The YouTube Music API as the app uses it: feeds, search, pages, library and account writes.
///
/// Android returned `Result<T>` from every call so the UI could show a real error; here calls are
/// `async throws` (``InnerTubeError`` for Innertube's own failures, `URLError` for transport), and
/// cancellation propagates as `CancellationError` rather than being reported as a failure. A call
/// whose session is rejected (HTTP 401/403) refreshes the session scope once and retries — cookies
/// rotate while the app is alive — but never loops and never signs the listener out.
public final class YTMusicRepository: Sendable {
    public let client: InnerTubeClient
    private let likeState: LikeState?
    private let caches = RepositoryCaches()
    static let log = "InnerTube"

    /// - Parameters:
    ///   - client: the Innertube session to call through.
    ///   - likeState: where liked ids are seeded; nil means ``LikeState/shared``.
    public init(client: InnerTubeClient = .shared, likeState: LikeState? = nil) {
        self.client = client
        self.likeState = likeState
    }

    // MARK: - Home

    /// The core personalised feed, with FEmusic_home's own continuation for ``moreHome(token:)``.
    /// Deliberately independent from the optional shelves below, so it can be painted immediately.
    /// Signed in, the continuation keeps paging into mood mixes and more personalised shelves;
    /// signed out it comes back empty.
    public func home() async throws -> HomeFeed {
        try await call("home") {
            let home = try await self.client.browse("FEmusic_home")
            return HomeFeed(shelves: InnerTubeParser.parseHome(home), continuation: InnerTubeParser.continuationToken(home))
        }
    }

    /// "Recently played", rendered independently at the top of the Home page. Nil signed out, and
    /// when the history is empty.
    public func homeRecentlyPlayed() async throws -> HomeShelf? {
        try await call("home:recent") { try await self.recentlyPlayed() }
    }

    /// Extra Home shelves, independently fetchable so each can appear as soon as it arrives.
    public func homeSupplement(browseId: String) async throws -> [HomeShelf] {
        try await call("home:\(browseId)") { try await self.shelves(of: browseId) }
    }

    public static let homeSupplementBrowseIds = ["FEmusic_new_releases", "FEmusic_explore"]

    /// More Home shelves past ``home()``'s first page, following FEmusic_home's own continuation.
    /// "Recently played" and the supplements are one-shot and don't participate.
    public func moreHome(token: String) async throws -> HomeFeed {
        try await call("home:more") {
            let response = try await self.client.browseContinuation(token)
            return HomeFeed(
                shelves: InnerTubeParser.parseHomeContinuation(response),
                continuation: InnerTubeParser.continuationToken(response)
            )
        }
    }

    /// The lead shelf: the account's listening history, newest first.
    ///
    /// YouTube's home already carries a "Listen again", but it ranks by how *often* something has
    /// been played rather than how recently, so it keeps leading with last month's favourites for
    /// days after a change of mood. The history feed reflects a play the moment it's registered.
    private func recentlyPlayed() async throws -> HomeShelf? {
        let songs: [Song]
        if await client.isSignedIn {
            songs = (try? await fetchHistory()) ?? []
        } else {
            songs = []
        }
        let recent = Array(songs.distinct(by: \.videoId).prefix(Self.recentLimit))
        if recent.isEmpty { return nil }
        return HomeShelf(
            title: Self.recentTitle,
            items: recent.map { ShelfItem(title: $0.title, subtitle: $0.artist, thumbnailUrl: $0.thumbnailUrl, videoId: $0.videoId, browseId: nil) }
        )
    }

    /// The raw fetch behind the recents shelf and ``history()``: one row per track, newest first.
    /// A track played three times today is three rows in the feed; the dedupe costs the times, which
    /// is fine for "what you have been listening to".
    private func fetchHistory() async throws -> [Song] {
        InnerTubeParser.collectSongsDeep(try await client.browse(Self.historyBrowseId)).distinct(by: \.videoId)
    }

    /// The account's listening history, in the order YouTube Music keeps it — the page opened when
    /// the recents shelf's twenty is not enough.
    public func history() async throws -> [Song] {
        try await call("history") { try await self.fetchHistory() }
    }

    /// Account listening history for the Recents feed (CarPlay's browse tree); empty signed out.
    public func recents() async throws -> [Song] {
        try await call("recents") {
            if await self.client.isSignedIn, let history = try? await self.fetchHistory(), !history.isEmpty {
                return history
            }
            return []
        }
    }

    /// Recommended discovery tracks for Quick Picks, excluding `excludedIds` (the recents).
    ///
    /// Tried in order until something is left: a "quick picks"/"mix"/"recommend" shelf on Home; every
    /// Home shelf but the first and anything history-flavoured; any Home track; New releases; and
    /// finally whatever was found even if all of it was excluded.
    public func quickPicks(excluding excludedIds: Set<String> = []) async throws -> [Song] {
        try await call("quickPicks") {
            let shelves = (try? await self.client.browse("FEmusic_home")).map(InnerTubeParser.parseHome) ?? []
            func songs(_ shelves: [HomeShelf], excluding: Set<String>) -> [Song] {
                shelves.flatMap { shelf in
                    shelf.items.compactMap { item -> Song? in
                        guard let id = item.videoId, !excluding.contains(id) else { return nil }
                        return Song(videoId: id, title: item.title, artist: InnerTubeParser.artistFromSubtitle(item.subtitle), thumbnailUrl: item.thumbnailUrl)
                    }
                }
            }
            if let shelf = shelves.first(where: { shelf in
                ["quick", "pick", "mix", "recommend"].contains { shelf.title.range(of: $0, options: .caseInsensitive) != nil }
            }) {
                let picks = songs([shelf], excluding: excludedIds)
                if !picks.isEmpty { return picks }
            }
            let candidates = shelves.count > 1
                ? shelves.dropFirst().filter { shelf in
                    !["recent", "history", "listen again"].contains { shelf.title.range(of: $0, options: .caseInsensitive) != nil }
                }
                : shelves
            let fromHome = songs(Array(candidates), excluding: excludedIds).distinct(by: \.videoId)
            if !fromHome.isEmpty { return fromHome }

            let allHome = songs(shelves, excluding: []).distinct(by: \.videoId)
            let unique = allHome.filter { !excludedIds.contains($0.videoId) }
            if !unique.isEmpty { return unique }

            let explore = (try? await self.shelves(of: "FEmusic_new_releases")) ?? []
            let fromExplore = songs(explore, excluding: excludedIds).distinct(by: \.videoId)
            if !fromExplore.isEmpty { return fromExplore }

            return allHome.isEmpty ? fromExplore : allHome
        }
    }

    static let historyBrowseId = "FEmusic_history"
    static let recentTitle = "Recents"
    /// Enough to scroll through, short of turning the shelf into the history page.
    static let recentLimit = 20

    private func shelves(of browseId: String) async throws -> [HomeShelf] {
        InnerTubeParser.parseHome(try await client.browse(browseId))
    }

    // MARK: - Explore

    /// The server-defined mood and genre categories shown on Explore.
    public func moodAndGenres() async throws -> [MoodGenreSection] {
        try await call("moods-and-genres") {
            InnerTubeParser.parseMoodAndGenres(try await self.client.browse("FEmusic_moods_and_genres"))
        }
    }
