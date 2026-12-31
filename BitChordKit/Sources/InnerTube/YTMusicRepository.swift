        try await call("moods-and-genres") {
            InnerTubeParser.parseMoodAndGenres(try await self.client.browse("FEmusic_moods_and_genres"))
        }
    }

    /// The playlist shelves behind one mood/genre category. Cached: the result also supplies the
    /// category tile's artwork, so a tap on a category whose cover already appeared costs nothing.
    public func moodGenreShelves(browseId: String, params: String?) async throws -> [HomeShelf] {
        let key = "\(browseId):\(params ?? "")"
        if let cached = await caches.moodGenre(key) { return cached }
        let shelves = try await call("mood-genre:\(browseId)") {
            InnerTubeParser.parseHome(try await self.client.browse(browseId, params: params))
        }
        await caches.storeMoodGenre(shelves, for: key)
        return shelves
    }

    /// A category card borrows the first real cover from the playlists it opens.
    public func moodGenreArtwork(browseId: String, params: String?) async throws -> String? {
        try await moodGenreShelves(browseId: browseId, params: params)
            .lazy.flatMap(\.items).compactMap(\.thumbnailUrl).first
    }

    // MARK: - Search

    /// Fetches only the first search page. Publishing it immediately keeps search responsive; the
    /// UI asks ``searchContinuation(token:filter:)`` for later pages as the list nears its end.
    public func searchPage(query: String, filter: SearchFilter) async throws -> InnerTubeParser.SearchPage {
        try await call("search:\(filter.rawValue)") {
            Self.deduplicated(InnerTubeParser.parseSearchPage(
                try await self.client.search(query, params: filter.params),
                includeVideos: filter == .videos
            ))
        }
    }

    /// The next page of a search, only when the result list needs it.
    public func searchContinuation(token: String, filter: SearchFilter) async throws -> InnerTubeParser.SearchPage {
        try await call("search:continuation") {
            Self.deduplicated(InnerTubeParser.parseSearchPage(
                try await self.client.searchContinuation(token),
                includeVideos: filter == .videos
            ))
        }
    }

    /// The first, most relevant page only — for callers that need candidates rather than a
    /// scrolling result screen (autoplay fallbacks, version matching).
    public func search(query: String, filter: SearchFilter) async throws -> [SearchResult] {
        try await searchPage(query: query, filter: filter).rows
    }

    /// What YouTube Music would suggest completing `input` to. Unfiltered on purpose: a suggestion
    /// is a query, and which tab it runs against is the user's to pick afterwards.
    public func searchSuggestions(input: String) async throws -> [String] {
        try await call("suggest") {
            InnerTubeParser.parseSearchSuggestions(try await self.client.searchSuggestions(input))
        }
    }

    /// Live media results for the typeahead phase, so the dropdown can show playable cards beside
    /// the text completions. Deliberately unauthenticated (see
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
