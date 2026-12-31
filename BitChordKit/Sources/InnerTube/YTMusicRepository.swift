eturn viaInnertube }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                DebugLog.w(Self.log, "accounts_list unavailable: \(error.localizedDescription)")
            }
            return InnerTubeParser.parseAccountChannels(try await self.client.accountSwitcher())
        }
    }

    // MARK: - Library

    /// Liked Music: the `LM` auto-playlist, addressed as a playlist browse id. Also the page a track
    /// has to disappear from the moment it stops being liked.
    public static let likedMusicBrowseId = "VLLM"
    /// Songs explicitly added to the library — distinct from Liked Music.
    static let librarySongsBrowseId = "FEmusic_liked_videos"
    /// Saved and own playlists; also what the "add to playlist" picker lists.
    static let libraryPlaylistsBrowseId = "FEmusic_liked_playlists"
    /// What the playlists shelf is called in a ``LibraryPage`` — the one shelf anything else looks for
    /// by name (the create tile leads it; rename and delete reach into it).
    public static let playlistsShelfTitle = "Playlists"
    /// Library shelves in display order.
    public static let libraryFeeds: [(title: String, browseId: String)] = [
        (playlistsShelfTitle, libraryPlaylistsBrowseId),
        ("Albums", "FEmusic_liked_albums"),
        ("Artists", "FEmusic_library_corpus_track_artists"),
        ("Subscriptions", "FEmusic_library_corpus_artists"),
        ("Podcasts", "FEmusic_library_non_music_audio_list"),
    ]
    /// A runaway feed can't hold a background load open forever.
    public static let maxPages = 10

    /// The whole library in one shot — requires a signed-in session.
    ///
    /// YouTube Music has no single "my library" feed: Liked Music is the `LM` auto-playlist, library
    /// songs are a separate feed, and every saved collection has its own browse id. They're fetched
    /// in parallel, and a feed that fails or is simply empty is dropped rather than failing the page.
    ///
    /// Liked Music is read one page at a time: the first page fills the Library tab and seeds
    /// ``LikeState``; the rest is synced in the background with ``syncLikedMusic(from:loadNext:)``
    /// using ``LibraryPage/likedContinuation``, so a liked track past the first page still reads as
    /// liked without holding this page open.
    public func library() async throws -> LibraryPage {
        try await call("library") {
            async let liked = try? self.browseSongs(browseId: Self.likedMusicBrowseId)
            async let added = (try? self.songsPaged(Self.librarySongsBrowseId)) ?? []
            let shelves = await withTaskGroup(of: (Int, HomeShelf).self) { group -> [HomeShelf] in
                for (index, feed) in Self.libraryFeeds.enumerated() {
                    group.addTask {
                        (index, HomeShelf(title: feed.title, items: (try? await self.itemsPaged(feed.browseId)) ?? []))
                    }
                }
                var collected: [(Int, HomeShelf)] = []
                for await result in group { collected.append(result) }
                return collected.sorted { $0.0 < $1.0 }.map(\.1).filter { !$0.items.isEmpty }
            }
            let likedPage = await liked
            let likedSongs = likedPage?.songs ?? []
            let likedIds = Set(likedSongs.map(\.videoId))
            await self.seedLiked(likedIds)
            return LibraryPage(
                likedSongs: likedSongs,
                // Thumbs-up'd tracks are also in the library feed; only what Liked Music doesn't
                // already cover is worth a second section.
                librarySongs: await added.filter { !likedIds.contains($0.videoId) },
                shelves: shelves,
                likedContinuation: likedPage?.continuation
            )
        }
    }

    /// Finishes syncing the liked collection into ``LikeState``, following `firstToken` page by page
    /// until the feed runs dry.
    ///
    /// Deliberately unbounded, unlike ``maxPages``: it seeds only video ids, so a long Liked Music
    /// library stays cheap, and stopping at a page cap would leave every liked track past that page
    /// reading as "not liked" (kushagrasinghx/BitChord#219). Guards only against a token repeating: a page
    /// pointing back at one already read would otherwise spin forever. A failed page (nil) ends the
    /// sync quietly; cancellation stops it before the next page is seeded.
    ///
    /// - Parameter loadNext: reads one page; defaults to ``moreSongs(token:)`` with failures read as
    ///   the end of the feed. Injectable so the loop is testable.
    public func syncLikedMusic(
        from firstToken: String?,
        loadNext: (@Sendable (String) async -> SongPage?)? = nil
    ) async {
        guard let firstToken else { return }
        let load = loadNext ?? { [self] token in try? await self.moreSongs(token: token) }
        var seen = Set<String>()
        var next: String? = firstToken
        while let token = next, seen.insert(token).inserted {
            guard let page = await load(token) else { return }
            if Task.isCancelled { return }
            await seedLiked(Set(page.songs.map(\.videoId)))
            next = page.continuation
        }
    }

    private func seedLiked(_ ids: Set<String>) async {
        let target = likeState
        await MainActor.run { (target ?? LikeState.shared).seedLiked(ids) }
    }

    /// The playlists a track can be added to. Paged, because accounts with long playlist collections
    /// otherwise lose everything past YouTube's first library-feed response.
    public func userPlaylists() async throws -> [UserPlaylist] {
        try await call("playlists") {
            InnerTubeParser.parseUserPlaylists(try await self.itemsPaged(Self.libraryPlaylistsBrowseId))
        }
    }

    /// Every playlist in the library, Liked Music and saved playlists included (first page).
    public func libraryPlaylists() async throws -> [ShelfItem] {
        try await call("libraryPlaylists") {
            InnerTubeParser.parseLibraryItems(try await self.client.browse(Self.libraryPlaylistsBrowseId))
        }
    }

    /// Every card behind a feed or "more" browse id (an artist's full Albums or Singles shelf, a
    /// library feed), following continuations up to ``maxPages`` — the "Show all" page.
    public func shelfItems(browseId: String, params: String? = nil) async throws -> [ShelfItem] {
        try await call("items:\(browseId)") { try await self.itemsPaged(browseId, params: params) }
    }

    // MARK: - Pages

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

    /// The complete track listing behind an album or playlist browse id — for callers that a