        if let cached = await caches.videoVersion(song.videoId) { return cached.song }
        // As in ``resolveAudio(for:using:)``: a miss is only worth remembering when there was a
        // query and every query actually answered.
        let queries = matcher.searchQueries(for: song)
        let pages: [VersionSearchPage]
        do {
            pages = try await searchVersionPages(
                queries: queries,
                filter: .videos,
                candidate: { results in results.compactMap(\.song) }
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
        DebugLog.w(Self.log, "video switch: no video match for '\(song.title)' by '\(song.artist)'")
        if pages.allSatisfy({ if case .success = $0 { return true } else { return false } }) {
            await caches.storeVideoVersion(nil, for: song.videoId)
        }
        return nil
    }

    private enum VersionSearchPage: Sendable {
        case success(query: String, candidates: [Song])
        case failure(query: String)
        case cancelled(query: String)

        var query: String {
            switch self {
            case .success(let query, _), .failure(let query), .cancelled(let query): return query
            }
        }
    }

    /// Runs the most specific query first. If it answers without a usable match, the remaining
    /// queries start together instead of waiting for each network round trip. A failed query stays
    /// a failure: callers must not turn it into a remembered "no version" answer.
    private func searchVersionPages(
        queries: [String],
        filter: SearchFilter,
        candidate: @Sendable ([SearchResult]) -> [Song]
    ) async throws -> [VersionSearchPage] {
        guard let first = queries.first else { return [] }
        let remaining = Array(queries.dropFirst())

        func fallbackPages() async throws -> [VersionSearchPage] {
            guard !remaining.isEmpty else { return [] }
            // This toolchain's `withTaskGroup` closure is non-throwing. Each child therefore
            // captures cancellation as a result and the parent rethrows it after cancelling
            // the remaining tasks.
            return await withTaskGroup(of: VersionSearchPage.self) { group in
                for query in remaining {
                    group.addTask {
                        do {
                            let results = try await self.search(query: query, filter: filter)
                            return .success(query: query, candidates: candidate(results))
                        } catch is CancellationError {
                            return .cancelled(query: query)
                        } catch {
                            return .failure(query: query)
                        }
                    }
                }

                var pages: [VersionSearchPage] = []
                var cancellation: VersionSearchPage?
                for await page in group {
                    if case .cancelled = page {
                        cancellation = page
                        group.cancelAll()
                        break
                    }
                    pages.append(page)
                }
                guard cancellation == nil else { throw CancellationError() }
                pages.sort { lhs, rhs in
                    guard let lhsIndex = queries.firstIndex(of: lhs.query),
                          let rhsIndex = queries.firstIndex(of: rhs.query) else { return false }
                    return lhsIndex < rhsIndex
                }
                return pages
            }
        }

        do {
            let results = try await search(query: first, filter: filter)
            let firstPage = VersionSearchPage.success(query: first, candidates: candidate(results))
            var pages = [firstPage]
            pages.append(contentsOf: try await fallbackPages())
            return pages
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            var pages = [VersionSearchPage.failure(query: first)]
            pages.append(contentsOf: try await fallbackPages())
            return pages
        }
    }

    // MARK: - Account

    /// Signed-in profile for the settings header.
    public func account() async throws -> Account {
        try await call("account") {
            guard let account = InnerTubeParser.parseAccount(try await self.client.accountMenu()) else {
                throw InnerTubeError.missingData("No account details")
            }
            return account
        }
    }

    /// The channels this login can act as — its own, plus any brand channels.
    ///
    /// Two endpoints are asked in turn because either can come back with no `accountItem` at all, and
    /// the two do not fail together. An empty list from the first is not an answer — it is a shape
    /// the parser didn't recognise — so it is treated the same as a failure.
    public func accountChannels() async throws -> [AccountChannel] {
        try await call("channels") {
            do {
                let viaInnertube = InnerTubeParser.parseAccountChannels(try await self.client.accountsList())
                if !viaInnertube.isEmpty { return viaInnertube }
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
