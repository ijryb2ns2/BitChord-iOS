        guard !song.isVideo else { return nil }
        if let cached = await caches.videoVersion(song.videoId) { return cached.song }
        let queries = matcher.searchQueries(for: song)
        let pages: [VersionSearchPage]
        do {
            pages = try await searchVersionPages(
                queries: queries,
                filter: .videos,
                candidate: { results in
                    results.compactMap { result in
                        guard case .track(let candidate) = result, candidate.isVideo else { return nil }
                        return candidate
                    }
                }
            )
        } catch is CancellationError {
            throw CancellationError()
        }
        var allCandidates: [Song] = []
        for page in pages {
            guard case .success(let query, let candidates) = page else { continue }
            allCandidates.append(contentsOf: candidates)
            if let match = matcher.bestMatch(among: candidates, for: song) {
                DebugLog.d(Self.log, "video switch: '\(song.title)' -> '\(match.title)' (\(query))")
                await caches.storeVideoVersion(match, for: song.videoId)
                return match
            }
        }
        if let match = matcher.bestMatch(among: allCandidates, for: song) {
            DebugLog.d(Self.log, "video switch: cross-query match '\(song.title)' -> '\(match.title)'")
            await caches.storeVideoVersion(match, for: song.videoId)
            return match
        }
        DebugLog.w(Self.log, "video switch: no music video for '\(song.title)' by '\(song.artist)'")
        if pages.allSatisfy({ if case .success = $0 { return true } else { return false } }) {
            await caches.storeVideoVersion(nil, for: song.videoId)
        }
        return nil
    }

    /// Search all query variants concurrently, but preserve their order and report per-query
    /// failures. A failed query is not a miss: it must not stop the remaining queries, and the
    /// caller only caches a negative answer when every query succeeded.
    private func searchVersionPages(
        queries: [String],
        filter: SearchFilter,
        candidate: ([SearchResult]) -> [Song]
    ) async throws -> [VersionSearchPage] {
        guard !queries.isEmpty else { return [] }
        return try await withTaskGroup(of: (Int, VersionSearchPage).self) { group in
            for (index, query) in queries.enumerated() {
                group.addTask {
                    do {
                        let results = try await self.search(query: query, filter: filter)
                        return (index, .success(query, candidate(results)))
                    } catch is CancellationError {
                        return (index, .cancelled)
                    } catch {
                        return (index, .failure(query, error))
                    }
                }
            }
            var pages = Array<VersionSearchPage?>(repeating: nil, count: queries.count)
            var cancelled = false
            while let (index, page) = await group.next() {
                pages[index] = page
                if case .cancelled = page {
                    cancelled = true
                    group.cancelAll()
                }
            }
            if cancelled { throw CancellationError() }
            return pages.compactMap { $0 }
        }
    }

    private enum VersionSearchPage {
        case success(String, [Song])
        case failure(String, Error)
        case cancelled
    }

    // MARK: - Artist / album / playlist

    public func artist(browseId: String) async throws -> ArtistPage {
        try await call("artist:\(browseId)") {
            let response = try await self.client.browse(browseId)
            let header = InnerTubeParser.artistHeader(response)
            return ArtistPage(
                name: header.name,
                description: header.description,
                thumbnailUrl: header.thumbnailUrl,
                subscriberCount: header.subscriberCount,
                songs: InnerTubeParser.collectSongsDeep(response),
                albums: InnerTubeParser.parseAlbums(response),
                videos: InnerTubeParser.collectVideosDeep(response),
                related: InnerTubeParser.parseArtistCards(response),
                browseId: browseId,
                params: InnerTubeParser.browseParams(response)
            )
        }
    }

    public func album(browseId: String) async throws -> AlbumPage {
        try await call("album:\(browseId)") {
            let response = try await self.client.browse(browseId)
            let header = InnerTubeParser.albumHeader(response)
            return AlbumPage(
                title: header.title,
                artist: header.artist,
                year: header.year,
                description: header.description,
                thumbnailUrl: header.thumbnailUrl,
                songs: InnerTubeParser.collectSongsDeep(response),
                browseId: browseId,
                params: InnerTubeParser.browseParams(response)
            )
        }
    }

    public func playlist(browseId: String) async throws -> PlaylistPage {
        try await call("playlist:\(browseId)") {
            let response = try await self.client.browse(browseId)
            let header = InnerTubeParser.playlistHeader(response)
            return PlaylistPage(
                title: header.title,
                description: header.description,
                thumbnailUrl: header.thumbnailUrl,
                author: header.author,
                songCount: header.songCount,
                songs: InnerTubeParser.collectSongsDeep(response),
                continuation: InnerTubeParser.continuationToken(response),
                browseId: browseId,
                params: InnerTubeParser.browseParams(response)
            )
        }
    }

    public func playlistContinuation(token: String) async throws -> [Song] {
        try await call("playlist:more") {
            InnerTubeParser.collectSongsDeep(try await self.client.browseContinuation(token))
        }
    }

    /// A channel's uploads tab, as the artist page's "Videos" section. The artist page itself
    /// only carries a few; this is the paged source for the full list.
    public func artistVideos(browseId: String, params: String? = nil) async throws -> ArtistVideosPage {
        try await call("artist-videos:\(browseId)") {
            let response = try await self.client.browse(browseId, params: params)
            return ArtistVideosPage(
                videos: InnerTubeParser.collectVideosDeep(response),
                continuation: InnerTubeParser.continuationToken(response),
                params: InnerTubeParser.browseParams(response)
            )
        }
    }

    public func artistVideosContinuation(token: String) async throws -> ArtistVideosPage {
        try await call("artist-videos:more") {
            let response = try await self.client.browseContinuation(token)
            return ArtistVideosPage(
                videos: InnerTubeParser.collectVideosDeep(response),
                continuation: InnerTubeParser.continuationToken(response),
                params: nil
            )
        }
    }

    // MARK: - Lyrics

    /// Plain lyrics for a track, from the official lyrics panel, or nil when the track has none.
    ///
    /// The panel's `lyrics` renderer carries the text directly; when it is a watch-queue fallback
    /// the text is a browse endpoint, so that continuation is followed. Both are read-only.
    public func lyrics(videoId: String) async throws -> LyricsResult? {
        try await call("lyrics:\(videoId)") {
            let response = try await self.client.player(videoId: videoId)
            guard let panel = InnerTubeParser.lyricsPanel(response) else { return nil }
            if let text = panel.text, !text.isEmpty {
                return LyricsResult(text: text, source: "YouTube Music")
            }
            guard let browseId = panel.browseId else { return nil }
            let lyricsResponse = try await self.client.browse(browseId, params: panel.params)
            guard let text = InnerTubeParser.lyricsText(lyricsResponse), !text.isEmpty else { return nil }
            return LyricsResult(text: text, source: "YouTube Music")
        }
    }

    // MARK: - Radio

    /// The mix behind a track: the watch-queue endpoint's `radio` continuation, which YouTube Music
    /// fills with the same-artist and same-genre queue. Falls back to the track's own `mix` browse
    /// endpoint when the player carries no queue.
    public func radio(videoId: String) async throws -> [Song] {
        try await call("radio:\(videoId)") {
            let response = try await self.client.player(videoId: videoId)
            if let continuation = InnerTubeParser.radioContinuation(response) {
                let first = InnerTubeParser.collectSongsDeep(response)
                var songs = first
                var token = continuation
                for _ in 0..<Self.radioPages {
                    let page = try await self.client.browseContinuation(token)
                    songs.append(contentsOf: InnerTubeParser.collectSongsDeep(page))
                    guard let next = InnerTubeParser.continuationToken(page) else { break }
                    token = next
                }
                return songs.distinct(by: \.videoId)
            }
            guard let mixId = InnerTubeParser.mixBrowseId(response) else { return [] }
            let mix = try await self.client.browse(mixId)
            return InnerTubeParser.collectSongsDeep(mix).distinct(by: \.videoId)
        }
    }

    /// More radio tracks past the first `radio(videoId)` pages. The first call already drains a
    /// few continuations, so this is only for the user scrolling past that window.
    public func radioContinuation(token: String) async throws -> [Song] {
        try await call("radio:more") {
            InnerTubeParser.collectSongsDeep(try await self.client.browseContinuation(token))
        }
    }

    private static let radioPages = 3

    // MARK: - Library

    /// The account's saved playlists, including the auto-generated ones (Liked, History, etc.).
    public func libraryPlaylists() async throws -> [PlaylistSummary] {
        try await call("library:playlists") {
            let response = try await self.client.browse("FEmusic_library_playlists")
            return InnerTubeParser.parseLibraryPlaylists(response)
        }
    }

    /// The account's liked songs. `likeState` is seeded from this so the heart button's initial
    /// state is the server's rather than the local store's.
    public func likedSongs() async throws -> [Song] {
        try await call("library:liked") {
            let response = try await self.client.browse("FEmusic_liked_videos")
            let songs = InnerTubeParser.collectSongsDeep(response)
            await likeState?.seedLiked(songs.map(\.videoId))
            return songs
        }
    }

    /// A page of the liked songs, for the library's paged list. The first page comes from
    /// ``likedSongs()`` so the seed happens once; this only follows continuations.
    public func likedSongsContinuation(token: String) async throws -> [Song] {
        try await call("library:liked:more") {
            InnerTubeParser.collectSongsDeep(try await self.client.browseContinuation(token))
        }
    }

    /// The account's subscribed artists, as the library's "Artists" tab.
    public func subscribedArtists() async throws -> [ArtistSummary] {
        try await call("library:artists") {
            InnerTubeParser.parseSubscribedArtists(try await self.client.browse("FEmusic_library_cards_artists"))
        }
    }

    /// Every saved album, for the library's "Albums" tab.
    public func savedAlbums() async throws -> [AlbumSummary] {
        try await call("library:albums") {
            InnerTubeParser.parseSavedAlbums(try await self.client.browse("FEmusic_library_cards_albums"))
        }
    }

    // MARK: - Account writes

    /// Likes or unlikes a track. The server's own response decides the new state, so the caller
    /// updates the local store from it rather than assuming the request succeeded.
    public func setLike(videoId: String, liked: Bool) async throws -> Bool {
        try await call("like:\(videoId)") {
            let response = try await self.client.like(videoId: videoId, liked: liked)
            return InnerTubeParser.likeStatus(response) ?? liked
        }
    }

    /// Subscribes or unsubscribes an artist channel.
    public func setSubscription(channelId: String, subscribed: Bool) async throws -> Bool {
        try await call("subscribe:\(channelId)") {
            let response = try await self.client.subscribe(channelId: channelId, subscribed: subscribed)
            return InnerTubeParser.subscriptionStatus(response) ?? subscribed
        }
    }

    /// Creates a playlist and returns its id.
    public func createPlaylist(title: String, description: String? = nil, privacy: PlaylistPrivacy = .private) async throws -> String {
        try await call("playlist:create") {
            let response = try await self.client.createPlaylist(title: title, description: description, privacy: privacy)
            guard let id = InnerTubeParser.playlistId(response) else {
                throw InnerTubeError(message: "YouTube Music did not return a playlist id.")
            }
            return id
        }
    }

    /// Adds a track to a playlist. A failed add is reported rather than swallowed: the playlist
    /// list can be refreshed and the user told it didn't take.
    public func addToPlaylist(playlistId: String, videoId: String) async throws {
        try await call("playlist:add") {
            try await self.client.addToPlaylist(playlistId: playlistId, videoId: videoId)
        }
    }

    /// Removes a track from a playlist. `setVideoId` is the row's id in the playlist (the
    /// `videoSetId`/`setVideoId`), which differs from the track's `videoId`; without it the server
    /// cannot remove the row.
    public func removeFromPlaylist(playlistId: String, setVideoId: String) async throws {
        try await call("playlist:remove") {
            try await self.client.removeFromPlaylist(playlistId: playlistId, setVideoId: setVideoId)
        }
    }

    /// Renames a playlist and/or changes its description.
    public func updatePlaylist(playlistId: String, title: String? = nil, description: String? = nil) async throws {
        try await call("playlist:update") {
            try await self.client.updatePlaylist(playlistId: playlistId, title: title, description: description)
        }
    }

    /// Deletes a playlist. The library list is refreshed by the caller after this resolves.
    public func deletePlaylist(playlistId: String) async throws {
        try await call("playlist:delete") {
            try await self.client.deletePlaylist(playlistId: playlistId)
        }
    }

    /// Marks a track as not interested, so it stops appearing in recommendations.
    public func markNotInterested(videoId: String) async throws {
        try await call("not-interested") {
            try await self.client.markNotInterested(videoId: videoId)
        }
    }

    // MARK: - Playback

    /// The playable URL for a track. The player asks for this on every play so the signature is
    /// always fresh; a cached URL would expire mid-session.
    public func streamURL(videoId: String) async throws -> URL {
        try await call("stream:\(videoId)") {
            try await self.client.streamURL(videoId: videoId)
        }
    }

    /// The video stream for a music video, with the same player request as the audio URL. The
    /// caller picks the quality; `nil` means the video has no playable stream (the audio path
    /// still works).
    public func videoStream(videoId: String, maxHeight: Int = 1080) async throws -> VideoStream? {
        try await call("video-stream:\(videoId)") {
            try await self.client.videoStream(videoId: videoId, maxHeight: maxHeight)
        }
    }

    /// Registers a play for history and recommendation signals. The server is best-effort here:
    /// a failure must not interrupt playback, so the error is logged and the call returns normally.
    public func recordPlay(videoId: String) async {
        do {
            try await call("record-play:\(videoId)") {
                try await self.client.recordPlay(videoId: videoId)
            }
        } catch {
            DebugLog.w(Self.log, "play record failed for \(videoId): \(error)")
        }
    }

    // MARK: - Session refresh

    /// Runs `operation` and, on a rejected session, refreshes the session scope once and retries.
    /// The refresh is shared across concurrent calls (``InnerTubeClient/refreshSessionScope()``),
    /// and a second rejection after the refresh is returned rather than looping.
    private func call<T>(_ label: String, _ operation: () async throws -> T) async throws -> T {
        do {
            return try await operation()
        } catch let error as InnerTubeError where error.isAuthRejection {
            DebugLog.w(Self.log, "\(label): session rejected, refreshing scope")
            try await client.refreshSessionScope()
            return try await operation()
        }
    }
}
