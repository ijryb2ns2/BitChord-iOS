    /// One page of a browse feed's tracks, and the token for the page after it.
    public struct SongPage: Hashable, Sendable {
        public var songs: [Song]
        public var continuation: String?
        /// Only ever non-empty for a playlist page — see ``InnerTubeParser/parsePlaylistShelf(_:)``.
        public var suggested: [Song]
        /// Whether the release is in the library. Only the first page can answer — a continuation
        /// carries rows and nothing else — so it is nil from ``moreSongs(token:)`` and must not
        /// overwrite what ``browseSongs(browseId:)`` established.
        public var library: LibraryState?
        /// Whether this page's playlist is one the account made rather than saved. Nil for an album,
        /// a continuation, or a page that doesn't say.
        public var owned: Bool?
        /// What the page calls itself — needed by callers that opened it with nothing but a browse
        /// id (a tapped link). Nil on a continuation.
        public var header: InnerTubeParser.BrowseHeader?
        /// The editorial blurb for the release, when it has one. Nil on a continuation.
        public var description: String?

        public init(
            songs: [Song],
            continuation: String?,
            suggested: [Song] = [],
            library: LibraryState? = nil,
            owned: Bool? = nil,
            header: InnerTubeParser.BrowseHeader? = nil,
            description: String? = nil
        ) {
            self.songs = songs
            self.continuation = continuation
            self.suggested = suggested
            self.library = library
            self.owned = owned
            self.header = header
            self.description = description
        }
    }

    /// The first page of an album/playlist's tracks, and nothing more. Following every continuation
    /// before returning meant a long playlist spent up to ten round trips on a spinner; the rest
    /// arrives through ``moreSongs(token:)`` behind a page that is already being read.
    public func browseSongs(browseId: String) async throws -> SongPage {
        try await call("browse:\(browseId)") {
            let response = try await self.client.browse(browseId)
            var page = browseId.hasPrefix("MPREb") ? try await self.albumPage(response) : Self.page(of: response)
            // Only a playlist has an owner in the sense that matters, and only its own first
            // response can be asked.
            if browseId.hasPrefix("VL") { page.owned = InnerTubeParser.parsePlaylistOwned(response) }
            return page
        }
    }

    /// Joins an album's metadata page to its authoritative track listing. Catalogue album pages
    /// sometimes carry only a handful of preview rows; their header play action names a backing
    /// playlist containing every track, so songs and paging come from there while the richer album
    /// header and controls come from the album response.
    private func albumPage(_ albumResponse: InnerTubeJSON) async throws -> SongPage {
        let metadata = Self.page(of: albumResponse)
        guard let playlistId = InnerTubeParser.parseAlbumPlaylistId(albumResponse) else { return metadata }
        var tracks = Self.page(of: try await client.browse("VL\(playlistId.removingPrefix("VL"))"))
        tracks.library = metadata.library
        tracks.header = metadata.header
        tracks.description = metadata.description
        return tracks
    }

    /// The page ``SongPage/continuation`` points at.
    public func moreSongs(token: String) async throws -> SongPage {
        try await call("browse:more") { Self.page(of: try await self.client.browseContinuation(token)) }
    }

    /// Whether `browseId` is a playlist the account made — asked on its own by whatever needs it
    /// without a page open (holding a playlist card offers Rename and Delete, and the card itself
    /// cannot say whether either applies).
    public func playlistOwned(browseId: String) async throws -> Bool? {
        try await call("owner:\(browseId)") { InnerTubeParser.parsePlaylistOwned(try await self.client.browse(browseId)) }
    }

    static func page(of response: InnerTubeJSON) -> SongPage {
        let library = InnerTubeParser.parseLibraryState(response)
        let header = InnerTubeParser.parseBrowseHeader(response)
        // A playlist page is scoped to its own shelf so its suggestions never read as songs the user
        // added. Anything else (album, library, history, or a continuation delivered as
        // onResponseReceivedActions) falls back to the layout-agnostic walk.
        if let shelf = InnerTubeParser.parsePlaylistShelf(response) {
            return SongPage(songs: shelf.songs, continuation: shelf.continuation, suggested: shelf.suggested, library: library, header: header)
        }
        return SongPage(
            // One response can name the same track twice — an album page with a "you might also
            // like" shelf, say.
            songs: InnerTubeParser.collectSongsDeep(response).distinct(by: \.videoId),
            continuation: InnerTubeParser.continuationToken(response),
            library: library,
            header: header,
            description: InnerTubeParser.parseDescription(response)
        )
    }

    /// The complete track listing behind an album or playlist browse id — for callers that act on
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
