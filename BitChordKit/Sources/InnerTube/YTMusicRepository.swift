    /// an id and little else. Fetched when a menu is opened, the only moment the answer is looked at.
    public func songMenu(videoId: String) async throws -> SongMenu {
        try await call("menu:\(videoId)") {
            guard let menu = InnerTubeParser.parseSongMenu(try await self.client.next(videoId: videoId), videoId: videoId) else {
                throw InnerTubeError.missingData("no menu for \(videoId)")
            }
            return menu
        }
    }

    public func rate(videoId: String, status: LikeStatus) async throws {
        try await call("rate:\(videoId)") { try await self.client.rate(videoId: videoId, status: status) }
    }

    /// Adds or removes a track from the library; `token` (from ``SongMenu``) says which.
    public func setLibraryStatus(token: String) async throws {
        try await call("library:feedback") { try await self.client.sendFeedback(token: token) }
    }

    /// Saves an album or playlist to the library, or removes it. `playlistId` is the one the page
    /// named — see ``LibraryState``.
    public func setSaved(playlistId: String, saved: Bool) async throws {
        try await call("library:\(playlistId)") { try await self.client.ratePlaylist(playlistId: playlistId, saved: saved) }
    }

    /// Subscribes to an artist's channel, or unsubscribes. `channelId` is the one the page's own
    /// subscribe button named — see ``SubscriptionState``.
    public func setSubscribed(channelId: String, subscribed: Bool) async throws {
        try await call("subscription:\(channelId)") { try await self.client.setSubscribed(channelId: channelId, subscribed: subscribed) }
    }

    /// Creates a playlist, optionally seeded with `videoIds`; returns its id.
    public func createPlaylist(title: String, privacy: PlaylistPrivacy, videoIds: [String] = []) async throws -> String {
        try await call("playlist:create") { try await self.client.createPlaylist(title: title, privacy: privacy, videoIds: videoIds) }
    }

    /// Adds tracks to a playlist; returns video id → the set-video-id YouTube minted, for splicing
    /// the row into a playlist on screen (its "remove" needs it).
    @discardableResult
    public func addToPlaylist(playlistId: String, videoIds: [String]) async throws -> [String: String] {
        try await call("playlist:add") { try await self.client.addToPlaylist(playlistId: playlistId, videoIds: videoIds) }
    }

    public func removeFromPlaylist(playlistId: String, entries: [PlaylistEntryRef]) async throws {
        try await call("playlist:remove") { try await self.client.removeFromPlaylist(playlistId: playlistId, entries: entries) }
    }

    public func renamePlaylist(playlistId: String, title: String) async throws {
        try await call("playlist:rename") { try await self.client.renamePlaylist(playlistId: playlistId, title: title) }
    }

    public func deletePlaylist(playlistId: String) async throws {
        try await call("playlist:delete") { try await self.client.deletePlaylist(playlistId: playlistId) }
    }

    // MARK: - Plumbing

    private func call<T: Sendable>(_ label: String, _ block: @Sendable () async throws -> T) async throws -> T {
        do {
            let value = try await block()
            DebugLog.d(Self.log, "\(label) ok")
            return value
        } catch let error as InnerTubeError where error.isAuthRejection {
            // Context cookies can rotate while the app is alive. Refresh once and retry.
            guard await client.isSignedIn else {
                DebugLog.w(Self.log, "\(label) failed: \(error.localizedDescription)")
                throw error
            }
            DebugLog.w(Self.log, "\(label) rejected; refreshing active session context once")
            await client.refreshSessionScope()
            do {
                return try await block()
            } catch {
                DebugLog.w(Self.log, "\(label) failed: \(error.localizedDescription)")
                throw error
            }
        } catch {
            if !(error is CancellationError) { DebugLog.w(Self.log, "\(label) failed: \(error.localizedDescription)") }
            throw error
        }
    }
}

/// The Lyrics tab's text for one video.
public struct YouTubeMusicLyrics: Hashable, Sendable {
    /// Non-blank lines, in order. The tab is untimed.
    public var lines: [String]
    /// The credit line under the lyrics ("Source: Musixmatch"), when present.
    public var source: String?

    public init(lines: [String], source: String?) {
        self.lines = lines
        self.source = source
    }
}

/// The repository's in-memory caches, behind an actor so concurrent screens can share them.
private actor RepositoryCaches {
    private var moodGenreShelves: [String: [HomeShelf]] = [:]
    /// Includes unchanged video fallbacks as well as matches: the queue prefetcher asks before a
    /// track becomes current, and remembering its answer makes the player switch use the exact
    /// rendition whose bytes were warmed.
    private var audioVersions: [String: Song] = [:]
    /// Video lookups from audio tracks; a stored nil means "no video found".
    private var videoVersions: [String: VideoLookup] = [:]

    struct VideoLookup { let song: Song? }

    func moodGenre(_ key: String) -> [HomeShelf]? { moodGenreShelves[key] }
    func storeMoodGenre(_ shelves: [HomeShelf], for key: String) {
        if moodGenreShelves[key] == nil { moodGenreShelves[key] = shelves }
    }
    func audioVersion(_ id: String) -> Song? { audioVersions[id] }
    func storeAudioVersion(_ song: Song, for id: String) { audioVersions[id] = song }
    func videoVersion(_ id: String) -> VideoLookup? { videoVersions[id] }
    func storeVideoVersion(_ song: Song?, for id: String) { videoVersions[id] = VideoLookup(song: song) }
}
