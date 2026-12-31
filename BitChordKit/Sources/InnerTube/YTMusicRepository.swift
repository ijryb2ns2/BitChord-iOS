the text completions. Deliberately unauthenticated (see
    /// ``InnerTubeClient/searchTypeahead(_:)``); confirmed searches go through
    /// ``searchPage(query:filter:)`` and are recorded properly.
    /// The first page of a filtered search made with no account, for matching many tracks at once
    /// (a Spotify import): the queries stay out of the account's search history, and the account's
    /// listening and language don't reorder the page.
    public func searchSignedOut(query: String, filter: SearchFilter) async throws -> [SearchResult] {
        try await call("search:\(filter.rawValue):signed-out") {
            Self.deduplicated(InnerTubeParser.parseSearchPage(
                try await self.client.searchSignedOut(query, params: filter.params),
                includeVideos: filter == .videos
            )).rows
        }
    }

    public func searchTypeahead(input: String) async throws -> InnerTubeParser.SearchPage {
        try await call("typeahead") {
            Self.deduplicated(InnerTubeParser.parseSearchPage(try await self.client.searchTypeahead(input), includeVideos: false))
        }
    }

    private static func deduplicated(_ page: InnerTubeParser.SearchPage) -> InnerTubeParser.SearchPage {
        InnerTubeParser.SearchPage(rows: page.rows.distinct(by: identityKey), continuation: page.continuation)
    }

    private static func identityKey(_ result: SearchResult) -> String {
        switch result {
        case .topTrack(let song), .track(let song): return "v:\(song.videoId)"
        case .browse(let item): return "b:\(item.browseId)"
        }
    }

    // MARK: - Versions (song ↔ music video)

    public func cachedAudioVersion(videoId: String) async -> Song? { await caches.audioVersion(videoId) }
    public func cachedVideoVersion(videoId: String) async -> Song? { await caches.videoVersion(videoId)?.song }

    /// The catalogue (audio-only) release of a music-video upload, found the way the "Switch to
    /// audio" toggle in the official app lands on it: searching the title and artist and taking the
    /// closest song match through `matcher`.
    ///
    /// Returns `song` unchanged when it isn't a video, or when nothing better turns up — playing the
    /// video's own audio beats guessing at a substitute (a Telugu folk video once resolved to an
    /// unrelated devotional track from exactly this path). An answer is remembered either way, so
    /// the prefetcher and the eventual player switch agree on the same rendition; a lookup whose
    /// search failed is not an answer and is asked again. Search already drops video rows outside
    /// the Videos filter, so every candidate is audio-only.
    public func resolveAudio(for song: Song, using matcher: some SongVersionMatching) async throws -> Song {
        guard song.isVideo else { return song }
        if let cached = await caches.audioVersion(song.videoId) { return cached }
        // A search that throws is not an answer, so its empty list must not become the remembered
        // miss either: an offline moment would otherwise keep every video in the lookahead as its
        // own audio for the rest of the session. A song with no usable title asks nothing, and is
        // likewise not an answer.
        let queries = matcher.searchQueries(for: song)
        let pages: [VersionSearchPage]
        do {
            pages = try await searchVersionPages(
                queries: queries,
                filter: .songs,
                candidate: { results in
                    results.compactMap(\.song)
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
                DebugLog.d(Self.log, "audio switch: '\(song.title)' -> '\(match.title)' (\(query))")
                await caches.storeAudioVersion(match, for: song.videoId)
                return match
            }
            // Music-video timing is visual timing, not the audio release's timing, so the manual
            // switch may use the exact official song/artist match despite a long intro or outro.
            if let match = matcher.bestOfficialAudio(forVideo: song, among: candidates) {
                DebugLog.d(Self.log, "audio switch: accepted video/runtime drift '\(song.title)' -> '\(match.title)' (\(query))")
                await caches.storeAudioVersion(match, for: song.videoId)
                return match
            }
        }
        // The first query can be dominated by live/cover uploads. Re-rank every successful page
        // together before giving up, rather than treating an unsuitable first page as final.
        if let match = matcher.bestMatch(among: allCandidates, for: song)
            ?? matcher.bestOfficialAudio(forVideo: song, among: allCandidates) {
            DebugLog.d(Self.log, "audio switch: cross-query match '\(song.title)' -> '\(match.title)'")
            await caches.storeAudioVersion(match, for: song.videoId)
            return match
        }
        DebugLog.w(Self.log, "audio switch: no official song match for '\(song.title)' by '\(song.artist)'")
        if pages.allSatisfy({ if case .success = $0 { return true } else { return false } }) {
            await caches.storeAudioVersion(song, for: song.videoId)
        }
        return song
    }

    /// The inverse of ``resolveAudio(for:using:)``: the music video of a catalogue track, or nil when
    /// there isn't one (remembered, unless the search itself failed).
    public func resolveVideo(for song: Song, using matcher: some SongVersionMatching) async throws -> Song? {
        guard !song.isVideo else { return nil }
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
                if !viaInnertube.isEmpty { r