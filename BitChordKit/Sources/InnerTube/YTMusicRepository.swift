ct on
    /// all of it at once ("Add to queue" on a card whose page was never opened). Queueing the first
    /// hundred rows of a three-hundred-track playlist and calling it the playlist would be a quieter
    /// kind of wrong than failing outright.
    public func allSongs(browseId: String) async throws -> [Song] {
        try await call("all:\(browseId)") {
            let songs = try await self.songsPaged(browseId)
            if songs.isEmpty { throw InnerTubeError.missingData("No tracks here") }
            return songs
        }
    }

    /// Every track behind a browse id, following continuations up to ``maxPages``. A failed page
    /// keeps whatever was already collected.
    func songsPaged(_ browseId: String) async throws -> [Song] {
        var order: [String] = []
        var byId: [String: Song] = [:]
        var response = try await client.browse(browseId)
        if browseId.hasPrefix("MPREb"), let playlistId = InnerTubeParser.parseAlbumPlaylistId(response) {
            response = try await client.browse("VL\(playlistId.removingPrefix("VL"))")
        }
        var page = 1
        while true {
            // Same shelf-scoping as page(of:): a playlist (Liked Music and the library songs feed
            // included) is read from its own shelf so a trailing suggestions shelf never joins in.
            let shelf = InnerTubeParser.parsePlaylistShelf(response)
            for song in shelf?.songs ?? InnerTubeParser.collectSongsDeep(response) {
                if byId.updateValue(song, forKey: song.videoId) == nil { order.append(song.videoId) }
            }
            guard let token = shelf?.continuation ?? InnerTubeParser.continuationToken(response), page < Self.maxPages else { break }
            page += 1
            guard let next = try? await client.browseContinuation(token) else { break }
            try Task.checkCancellation()
            response = next
        }
        return order.compactMap { byId[$0] }
    }

    /// Every saved library card behind a feed browse id, following continuations. Library shelves
    /// often stop at about twenty-five rows unless their continuation is followed; these are
    /// background loads, so collecting the full bounded set beats a shelf that looks complete and
    /// silently is not.
    func itemsPaged(_ browseId: String, params: String? = nil) async throws -> [ShelfItem] {
        var order: [String] = []
        var byKey: [String: ShelfItem] = [:]
        var response = try await client.browse(browseId, params: params)
        var page = 1
        while true {
            let parsed = InnerTubeParser.parseLibraryItemPage(response)
            for item in parsed.items {
                let key = item.browseId ?? item.videoId ?? "\(item.title)\n\(item.subtitle)"
                if byKey[key] == nil {
                    byKey[key] = item
                    order.append(key)
                }
            }
            guard let token = parsed.continuation, page < Self.maxPages else { break }
            page += 1
            guard let next = try? await client.browseContinuation(token) else { break }
            try Task.checkCancellation()
            response = next
        }
        return order.compactMap { byKey[$0] }
    }

    /// Artist page. The landing page only lists ~5 songs, so the linked "Top songs" playlist is
    /// fetched to fill the list out, and every release shelf with a "more" link (Albums, Singles &
    /// EPs) is fetched in full.
    public func artistPage(browseId: String) async throws -> ArtistPage {
        try await call("artist:\(browseId)") {
            var page = InnerTubeParser.parseArtistPage(try await self.client.browse(browseId))
            let moreSongs = page.moreSongsBrowseId
            async let fullSongs: [Song]? = self.fullSongList(moreSongs)
            let sections = page.sections
            let fullShelves = await withTaskGroup(of: (Int, HomeShelf).self) { group -> [HomeShelf] in
                for (index, shelf) in sections.enumerated() {
                    group.addTask {
                        guard let more = shelf.moreBrowseId,
                              let items = try? await self.itemsPaged(more, params: shelf.moreParams),
                              !items.isEmpty else { return (index, shelf) }
                        var full = shelf
                        full.items = items
                        return (index, full)
                    }
                }
                var collected: [(Int, HomeShelf)] = []
                for await result in group { collected.append(result) }
                return collected.sorted { $0.0 < $1.0 }.map(\.1)
            }
            if let songs = await fullSongs, !songs.isEmpty { page.songs = songs }
            page.sections = fullShelves
            return page
        }
    }

    private func fullSongList(_ playlistBrowseId: String?) async -> [Song]? {
        guard let playlistBrowseId else { return nil }
        return try? await songsPaged(playlistBrowseId)
    }

    // MARK: - Radio and track metadata

    /// What YouTube Music would play on after `videoId`. Feeds AutoPlay; the seed track itself comes
    /// back first, so callers filter what they already have.
    public func radio(videoId: String) async throws -> [Song] {
        try await call("radio:\(videoId)") { InnerTubeParser.parseWatchQueue(try await self.client.next(videoId: videoId)) }
    }

    /// The artist and album pages a track links out to. Search rows carry them, but home cards and
    /// anything sitting in a queue often don't; a track's own watch queue entry always names both.
    public func trackLinks(videoId: String) async throws -> Song {
        try await call("links:\(videoId)") {
            guard let song = InnerTubeParser.parseWatchQueue(try await self.client.next(videoId: videoId)).first(where: { $0.videoId == videoId }) else {
                throw InnerTubeError.missingData("no watch entry for \(videoId)")
            }
            return song
        }
    }

    /// What YouTube says about this exact upload, for the Song info sheet. The counts and dates are
    /// youtube.com's own `next` answer, asked anonymously as the WEB client (Best Part's `webNext`)
    /// so the listener's history is untouched; that call failing throws, and the sheet offers
    /// Retry. The credits are the credits page (`MPTC<videoId>`, Android's `fetchCredits`), asked
    /// alongside; a failure there only leaves the credits out.
    public func songInfo(videoId: String) async throws -> SongInfo {
        guard Self.youtubeVideoId.matches(videoId) else { return SongInfo() }
        async let credits = try? await client.browse("MPTC\(videoId)")
        var info = try InnerTubeParser.parseSongInfo(try await client.webNext(videoId: videoId))
        let creditsPage = await credits
        info.credits = creditsPage.map(InnerTubeParser.parseSongCredits) ?? []
        return info
    }

    /// The lyrics YouTube Music's Lyrics tab shows for exactly this video: `next` → the Lyrics tab's
    /// browse id → `browse`. Plain lines (the tab is untimed); nil when the track has no lyrics, the
    /// id isn't a YouTube video id, or any step fails — a lyrics source answers "none", it doesn't
    /// throw.
    public func lyrics(videoId: String) async -> YouTubeMusicLyrics? {
        guard Self.youtubeVideoId.matches(videoId) else { return nil }
        guard let next = try? await client.next(videoId: videoId),
              let endpoint = InnerTubeParser.lyricsEndpoint(next),
              let page = try? await client.browse(endpoint.browseId, params: endpoint.params),
              let lines = InnerTubeParser.parseLyrics(page) else { return nil }
        return YouTubeMusicLyrics(lines: lines, source: InnerTubeParser.parseLyricsSource(page))
    }

    /// Timed caption cues for the video, a last-resort lyrics source; nil when there are none or the
    /// request fails.
    public func transcriptLyrics(videoId: String) async -> [InnerTubeTranscriptCue]? {
        guard Self.youtubeVideoId.matches(videoId),
              let response = try? await client.transcript(videoId: videoId) else { return nil }
        return InnerTubeParser.parseTranscript(response)
    }

    /// A YouTube video id, as opposed to anything else that can be a media id (a local file's URI, a
    /// source's own key).
    static let youtubeVideoId = TextPattern(#"[A-Za-z0-9_-]{11}"#)

    // MARK: - Writes

    /// The account's own state for one track — rating and library membership. A lookup rather than
    /// something cached with the song: the feedback tokens are per-row, and a queued track carries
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
        }