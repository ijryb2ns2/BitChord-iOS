import BitChordCore
import Canvas
import InnerTube
import PlaybackQueue
import SwiftUI
import Theming

/// An album or playlist page (ports ui/screens/DetailScreen.kt's release half, placed the way
/// MainActivity.kt places it).
///
/// The page paints itself in the artwork's colours: the wash behind everything, the sleeve across
/// the top running up under the bar, and glass across the join so the two read as one surface.
/// Under the sleeve: the title, the credit (tap → the artist), the metadata line and the circles —
/// save to library (signed in, where YouTube offers it), Shuffle, Play, search this list, More (the
/// release's actions sheet). Then the About block (albums), the track list — filtered live by the
/// search field, reordered by the bar's sort button, album rows numbered by the sleeve — and a
/// playlist's Suggested songs with their add buttons.
/// What Apple's blurb lookup depends on: the page's kind, name and artist, and whether YouTube
/// already answered, so the fetch only runs when it would add something.
private struct AppleNotesQuery: Hashable {
    var type: BrowseType
    var title: String
    var credit: String
    var hasOwnNotes: Bool
}

struct AlbumPlaylistScreen: View {
    let browseId: String
    let seed: BrowseItem?

    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @State private var opened = false
    @State private var searching = false
    @State private var query = ""
    /// Whether the header's title has gone under the bar, read only by ``DetailBar``.
    @State private var bar = DetailBarState()
    @State private var trackList = ViewMemo<DetailTrackList.Input, DetailTrackList>()
    /// The album's looping clip over the sleeve, when its label published one.
    @State private var canvas: CanvasArtwork?
    @FocusState private var searchFocused: Bool
    /// The wide header's description is three lines until MORE is pressed, as the desktop clamps it.
    @State private var descriptionExpanded = false
    /// Apple Music's blurb, fetched when YouTube Music has none for this release.
    @State private var appleNotes: String?

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }

    private var page: DetailPage {
        store.page(browseId) ?? DetailPage(
            browseId: browseId, title: seed?.title ?? "", subtitle: seed?.subtitle ?? "",
            thumbnailUrl: seed?.thumbnailUrl, songs: .loading, type: type
        )
    }

    private var type: BrowseType { BrowseType.of(browseId: browseId, fallback: seed?.type ?? .playlist) }

    /// The About text: YouTube Music's own blurb when the release has one, else Apple's. YouTube's
    /// is what the desktop shows; most releases simply have none, which is why the block was
    /// usually missing, and Apple's editorial note fills that gap.
    private func aboutText(_ page: DetailPage) -> String? {
        if let own = page.description?.trimmingCharacters(in: .whitespacesAndNewlines), !own.isEmpty { return own }
        return appleNotes
    }

    var body: some View {
        let page = page
        ArtworkPaletteReader(artwork: page.headerArtwork(wide: false)) { palette in
            GeometryReader { proxy in
                content(page: page, palette: palette, size: proxy.size, topInset: proxy.safeAreaInsets.top,
                        bottomInset: proxy.safeAreaInsets.bottom)
            }
            // Named outside the scroll view, on a view that keeps the safe area: its origin is the
            // bar's bottom edge, where the header's title hands over (DetailTitleHandOff).
            .coordinateSpace(name: "detail")
            .background(ArtworkWash(palette: palette))
            .environment(\.colorScheme, palette.background.luminance < 0.5 ? .dark : .light)
        }
        .modifier(DetailBar(state: bar, title: page.title))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            // Shown again after being left: a Spotify page goes on matching the rows it hadn't.
            if opened {
                await store.resumeSpotifyPage(browseId)
                return
            }
            opened = true
            await store.openPage(browseId, seed: seed, type: type)
        }
        .task(id: CanvasQuery(type: page.type, title: page.title, credit: credit(of: page), enabled: canvasAllowed,
                              spotifyFirst: settings.prioritizeSpotifyCanvas)) {
            await loadCanvas(page: page)
        }
        // Only when YouTube's own blurb is missing, and only for a record: Apple's editorial note
        // exists for releases, and the page can fill the About block in behind the header.
        .task(id: AppleNotesQuery(type: page.type, title: page.title, credit: credit(of: page),
                                  hasOwnNotes: !(page.description?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true))) {
            guard type == .album, page.description?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true,
                  !page.title.isEmpty, !credit(of: page).isEmpty else { return }
            appleNotes = await AppleAlbumNotesLoader.shared.notes(album: page.title, artist: credit(of: page))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.detail")
    }

    // MARK: - Content

    @ViewBuilder
    private func content(page: DetailPage, palette: ArtworkPalette, size: CGSize, topInset: CGFloat, bottomInset: CGFloat) -> some View {
        let artHeight = detailArtHeight(size: size, topInset: topInset, isArtist: false)
        // From an iPad's width up the page takes the desktop's shape: the sleeve as a card on the
        // left, the release's own column beside it. Under it the layout stays the phone's, which is
        // what Android does and what the sleeve's full-bleed form was drawn for.
        let wide = size.width >= 700
        let tracks = trackList.value(for: DetailTrackList.Input(songs: page.songs.value ?? [], suggested: page.suggestedSongs,
                                                                sort: settings.detailSongSort(for: browseId), query: query),
                                     DetailTrackList.init)
        let suggested = tracks.suggested
        // Every row qualifies on a page that is itself a reading of this device, where the badge
        // would say nothing.
        let downloadedTint: Color? = LocalBrowseID.isLocal(browseId) ? nil : palette.accentColor

        ScrollViewReader { reader in
            ScrollView {
                // The header sits outside the lazy stack: it reports how far the page has scrolled,
                // and a lazy stack drops it once it is out of sight — which put the bar's title
                // back to hidden just as the header's own title had gone under it.
                VStack(spacing: 0) {
                header(page: page, palette: palette, artHeight: artHeight, wide: wide, songs: tracks.sorted, playtime: tracks.playtime)
                    // A wide header has no picture running up under the bar, so it starts clear of
                    // it; without this its title sat behind the bar and the bar kept its own title.
                    .padding(.top, wide ? topInset + 6 : 0)
                    .id("header")
                LazyVStack(spacing: 0) {
                    if searching {
                        DetailSearchField(query: $query, focused: $searchFocused, palette: palette, onClose: closeSearch)
                            .id("search")
                    }
                    // Both a record and a playlist carry an editorial note, and Android's
                    // DetailScreen shows either; iOS used to show only the album's, so a
                    // curator's playlist arrived with no explanation of what it is for.
                    if let description = aboutText(page), !wide {
                        AboutSection(title: page.type == .album ? L10n.aboutAlbum : "About this playlist",
                                     text: description, palette: palette)
                            .padding(.bottom, 12)
                    }
                    trackRows(page: page, palette: palette, queue: tracks.rows, numbers: tracks.numbers,
                              downloadedTint: downloadedTint, wide: wide)
                    if !suggested.isEmpty {
                        DetailSectionHeading(title: L10n.suggested, palette: palette)
                        ForEach(Array(suggested.enumerated()), id: \.element.videoId) { index, song in
                            SuggestedSongRow(song: song, palette: palette) {
                                player.play(suggested, startAt: index, source: source(page))
                            } onMore: {
                                openSongMenu(song, page: page)
                            } onAdd: {
                                Task { await store.addSuggestedSong(browseId, song: song) }
                            }
                            .prefetchingCovers(after: index, in: suggested) { [$0.thumbnailUrl] }
                            if index < suggested.count - 1 { RowDivider(color: palette.dividerColor) }
                        }
                    }
                }
                }
                .padding(.bottom, detailBottomInset(bottomInset: bottomInset, isPlaying: player.currentSong != nil))
            }
            .ignoresSafeArea(edges: .top)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: searching) { _, isSearching in
                // Opening the search carries the page up to it, so the field lands under the bar
                // with the tracks beneath it.
                guard isSearching else { return }
                searchFocused = true
                // The list runs up under the bar, so "top" would park the field beneath it: the
                // anchor is set just clear of the bar instead (Android scrolls to the item less the
                // top bar's padding).
                let viewport = size.height + topInset
                let anchor = UnitPoint(x: 0.5, y: viewport > 0 ? min(0.5, (topInset + 8) / viewport) : 0)
                withAnimation(.easeInOut(duration: 0.3)) { reader.scrollTo("search", anchor: anchor) }
            }
        }
    }

    private func header(page: DetailPage, palette: ArtworkPalette, artHeight: CGFloat, wide: Bool, songs: [Song],
                        playtime: String?) -> some View {
        let lines = DetailText.headerLines(subtitle: page.subtitle, type: page.type, trackCount: songs.count,
                                           playtime: playtime)
        // A browse card's subtitle sometimes omits the artist; the tracks know who it is.
        let credit = lines.credit.isEmpty ? (songs.first?.artist ?? "") : lines.credit
        let artist = songs.first
        if wide {
            return AnyView(desktopHeader(page: page, palette: palette, artHeight: artHeight, songs: songs,
                                         playtime: playtime))
        }
        return AnyView(ZStack(alignment: .bottom) {
            DetailArtworkHeaderBackground(artwork: sleeveArtwork(page, songs: songs, wide: false),
                                          pixels: wide && page.wideHeaderUrl != nil ? ArtworkSize.player : ArtworkSize.header,
                                          // Their faces sit in the upper half.
                                          cropAnchor: page.hasHeaderPicture ? .top : .center,
                                          palette: palette, artHeight: artHeight,
                                          reduceBlur: settings.reduceDynamicBlur, canvas: canvas)
            VStack(spacing: 0) {
                Text(page.title)
                    .font(CollectionsType.headline)
                    .foregroundStyle(palette.onBackgroundColor)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("detail.title")
                    .modifier(DetailTitleHandOff(state: bar, space: "detail", active: artHeight > 0))
                if !credit.isEmpty {
                    creditLine(credit, artist: artist, palette: palette)
                        .padding(.top, 2)
                }
                if !lines.meta.isEmpty {
                    Text(lines.meta)
                        .font(CollectionsType.labelSmall)
                        .tracking(0.7)
                        .foregroundStyle(palette.onBackgroundVariantColor)
                        .lineLimit(1)
                        .padding(.top, 5)
                }
                if !songs.isEmpty {
                    actionRow(page: page, songs: songs)
                        .padding(.top, 14)
                }
            }
            .padding(.horizontal, CollectionsMetrics.headerGutter)
            .padding(.bottom, 14)
        })
    }

    /// The desktop's release header: the sleeve as a card, the title and its facts in a column
    /// beside it, and the actions under the words rather than across the bottom of a picture.
    private func desktopHeader(page: DetailPage, palette: ArtworkPalette, artHeight: CGFloat, songs: [Song],
                               playtime: String?) -> some View {
        // The card is the picture here; the page's wash is already behind everything. Below the
        // title the desktop prints the artist alone, the release's metadata in sentence case, a
        // three-line description with MORE, and Shuffle · Play · save on the left with filter,
        // search and More pushed to the right edge.
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 34) {
                ReleaseSleeve(artwork: sleeveArtwork(page, songs: songs, wide: false),
                              collage: page.type == .playlist ? collageUrls(songs) : [],
                              canvas: canvas)
                    .frame(width: 260, height: 260)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .shadow(color: .black.opacity(0.35), radius: 20, y: 12)
                VStack(alignment: .leading, spacing: 7) {
                    Text(page.title)
                        .font(.system(size: 38, weight: .bold))
                        .foregroundStyle(palette.onBackgroundColor)
                        .lineLimit(2)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("detail.title")
                    Text(creditLineText(page: page, songs: songs))
                        .font(.system(size: 22, weight: .regular))
                        .foregroundStyle(palette.onBackgroundColor.opacity(0.9))
                        .lineLimit(1)
                    let meta = desktopMeta(page: page, songs: songs, playtime: playtime)
                    if !meta.isEmpty {
                        Text(meta)
                            .font(.system(size: 13))
                            .foregroundStyle(palette.onBackgroundVariantColor)
                            .lineLimit(1)
                            .padding(.top, 2)
                    }
                    if let description = aboutText(page) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(description)
                                .font(.system(size: 15))
                                .foregroundStyle(palette.onBackgroundVariantColor)
                                .lineLimit(descriptionExpanded ? nil : 3)
                                .frame(maxWidth: 440, alignment: .leading)
                            if !descriptionExpanded && description.count > 180 {
                                Button {
                                    withAnimation(.easeInOut(duration: 0.2)) { descriptionExpanded = true }
                                } label: {
                                    Text("MORE")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(palette.onBackgroundColor)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("detail.descriptionMore")
                            }
                        }
                        .padding(.top, 10)
                    }
                    if !songs.isEmpty {
                        desktopActions(page: page, songs: songs, size: 36)
                            .padding(.top, 18)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 40)
            .padding(.top, 18)
            .padding(.bottom, 12)
            // The bar takes the title once the whole header has gone under it, not when
            // the title itself touches the bar.
            Color.clear.frame(height: 1)
                .modifier(DetailTitleHandOff(state: bar, space: "detail", active: artHeight > 0))
        }
    }

    /// The artist alone under the title, as the desktop prints it; the tracks know who it is when
    /// the browse subtitle named only the release.
    private func creditLineText(page: DetailPage, songs: [Song]) -> String {
        if let artist = songs.lazy.compactMap({ $0.artist.isEmpty ? nil : $0.artist }).first { return artist }
        let lines = DetailText.headerLines(subtitle: page.subtitle, type: page.type, trackCount: songs.count)
        return lines.credit
    }

    /// "Album • 2024 • 17 songs • 49 minutes": the desktop's metadata line, in sentence case and
    /// with bullets, where the phone header prints it upper-cased with middots.
    private func desktopMeta(page: DetailPage, songs: [Song], playtime: String?) -> String {
        let parts = page.subtitle
            .components(separatedBy: CharacterSet(charactersIn: "•·,"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let yearText = parts.first { $0.count == 4 && $0.allSatisfy(\.isNumber) }
            ?? parts.first { $0.hasSuffix("年") }
        let year = yearText.map { $0.hasSuffix("年") ? String($0.dropLast()) : $0 }
        let kind = DetailText.label(of: page.type)
        return [kind, year, songs.isEmpty ? nil : L10n.trackCountPlural(songs.count), playtime]
            .compactMap { $0 }
            .joined(separator: " • ")
    }

    /// Shuffle, Play and save on the left; filter, search and More against the right edge, as
    /// `DetailHeader` lays its actions out.
    private func desktopActions(page: DetailPage, songs: [Song], size: CGFloat) -> some View {
        let library = store.service.isSignedIn ? page.library : nil
        return HStack(spacing: 10) {
            CircleIconButton(symbol: AppSymbol.shuffle, label: L10n.shuffle, size: size, haptic: .resume,
                             identifier: "detail.shuffle") {
                player.shufflePlay(songs.playable, source: source(page))
            }
            PlayPill(iconOnly: false, size: size) {
                player.play(songs.playable, startAt: 0, source: source(page))
            }
            if let library {
                CircleIconButton(symbol: library.saved ? AppSymbol.check : AppSymbol.plus,
                                 label: library.saved ? L10n.removeFromLibrary : L10n.addToLibrary,
                                 size: size, haptic: library.saved ? .toggleOff : .toggleOn,
                                 identifier: "detail.library") {
                    Task { await store.toggleLibrary(browseId) }
                }
            }
            Spacer(minLength: 12)
            SongSortButton(browseId: browseId)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: size, height: size)
                .background(.ultraThinMaterial, in: Circle())
                .accessibilityIdentifier("detail.filter")
            CircleIconButton(symbol: searching ? AppSymbol.close : AppSymbol.search,
                             label: searching ? L10n.closeSearch : L10n.searchThisList, size: size,
                             identifier: "detail.search") {
                if searching { closeSearch() } else { searching = true }
            }
            CircleIconButton(symbol: AppSymbol.more, label: L10n.more, size: size, identifier: "detail.more") {
                openPageMenu(page: page, songs: songs)
            }
        }
    }

    /// What the page draws as its sleeve: the release's own picture, and for a playlist whose
    /// header came without one, the first track's cover rather than an empty wash.
    private func sleeveArtwork(_ page: DetailPage, songs: [Song], wide: Bool) -> String? {
        page.headerArtwork(wide: wide) ?? songs.lazy.compactMap(\.thumbnailUrl).first { !$0.isEmpty }
    }

    /// The first four tracks' covers, for a playlist whose own art is a collage of what is in it —
    /// YouTube Music ships one for its editorial playlists, and this device draws the same shape
    /// rather than a single song's cover standing for the whole list.
    private func collageUrls(_ songs: [Song]) -> [String] {
        var seen: Set<String> = []
        var urls: [String] = []
        for song in songs {
            guard let url = song.thumbnailUrl, !url.isEmpty, seen.insert(url).inserted else { continue }
            urls.append(url)
            if urls.count == 4 { break }
        }
        return urls
    }

    @ViewBuilder
    private func creditLine(_ credit: String, artist: Song?, palette: ArtworkPalette) -> some View {
        let text = Text(credit)
            .font(CollectionsType.title)
            .foregroundStyle(palette.accentColor)
            .lineLimit(1)
        if let artist, let id = artist.artistId, !id.isEmpty {
            Button {
                model.router.open(.artist(browseId: id, seed: BrowseItem(browseId: id, title: artist.artist, subtitle: L10n.artist,
                                                                          thumbnailUrl: nil, type: .artist)))
            } label: { text }
                .buttonStyle(.plain)
                .accessibilityIdentifier("detail.credit")
        } else {
            text
        }
    }

    /// Every release action is a circle; five of them come down a size so the row stays inside the
    /// header's gutter.
    private func actionRow(page: DetailPage, songs: [Song]) -> some View {
        let library = store.service.isSignedIn ? page.library : nil
        let circles = (library == nil ? 0 : 1) + 3
        let full = circles >= 4
        let size: CGFloat = full ? 46 : 50
        return HStack(spacing: full ? 8 : 10) {
            if let library {
                // A tick, not a filled plus: the pair reads "not yet / done", which is the state.
                CircleIconButton(symbol: library.saved ? AppSymbol.check : AppSymbol.plus,
                                 label: library.saved ? L10n.removeFromLibrary : L10n.addToLibrary,
                                 size: size, haptic: library.saved ? .toggleOff : .toggleOn, identifier: "detail.library") {
                    Task { await store.toggleLibrary(browseId) }
                }
            }
            CircleIconButton(symbol: AppSymbol.shuffle, label: L10n.shuffle, size: size, haptic: .resume, identifier: "detail.shuffle") {
                player.shufflePlay(songs.playable, source: source(page))
            }
            PlayPill(iconOnly: true, size: size) {
                player.play(songs.playable, startAt: 0, source: source(page))
            }
            CircleIconButton(symbol: searching ? AppSymbol.close : AppSymbol.search,
                             label: searching ? L10n.closeSearch : L10n.searchThisList, size: size, identifier: "detail.search") {
                if searching { closeSearch() } else { searching = true }
            }
            CircleIconButton(symbol: AppSymbol.more, label: L10n.more, size: size, identifier: "detail.more") {
                openPageMenu(page: page, songs: songs)
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func trackRows(page: DetailPage, palette: ArtworkPalette, queue: [Song], numbers: [String: Int],
                           downloadedTint: Color?, wide: Bool = false) -> some View {
        switch page.songs {
        case .loading:
            ForEach(0..<8, id: \.self) { _ in SongRowSkeleton() }
        case .error(let message):
            MessageState(message: message, textColor: palette.onBackgroundVariantColor)
        case .success(let all):
            let matching = store.isMatchingSpotifyPage(browseId)
            // Every row on an album carries the same sleeve, so an album numbers its rows instead.
            let numbered = page.type == .album
            if queue.isEmpty && !all.isEmpty {
                MessageState(message: L10n.nothingMatches(query), textColor: palette.onBackgroundVariantColor)
            }
            if wide && numbered {
                // The desktop's album list is not the playlist table: one two-line row per track
                // (title, artist beneath), no header, the sleeve standing for the whole list.
                ForEach(queue.indices, id: \.self) { position in
                    let song = queue[position]
                    DesktopAlbumRow(
                        song: song.withFallbackArtwork(page.thumbnailUrl),
                        number: numbers[song.videoId],
                        palette: palette,
                        downloadedTint: downloadedTint,
                        activeTint: palette.accentColor
                    ) {
                        player.play(queue, startAt: position, source: source(page))
                    } onMore: {
                        openSongMenu(song, page: page)
                    }
                    if position < queue.count - 1 { RowDivider(color: palette.dividerColor) }
                }
            } else if wide {
                // The desktop's track table (AlbumPage.tsx / PlaylistPage.tsx): Song, Artist,
                // Album and Time in columns, headed, rather than one phone row per line.
                DesktopTrackHeader(palette: palette, showsCover: !numbered)
                ForEach(queue.indices, id: \.self) { position in
                    let song = queue[position]
                    DesktopTrackRow(
                        song: song.withFallbackArtwork(page.thumbnailUrl),
                        // The track's place on the release, not in what a filter or sort left.
                        number: numbered ? numbers[song.videoId] : nil,
                        showsCover: !numbered,
                        album: song.albumName ?? page.title,
                        palette: palette,
                        downloadedTint: downloadedTint,
                        activeTint: palette.accentColor
                    ) {
                        player.play(queue, startAt: position, source: source(page))
                    } onMore: {
                        openSongMenu(song, page: page)
                    }
                    .prefetchingCovers(after: position, in: numbered ? [] : queue) {
                        [$0.withFallbackArtwork(page.thumbnailUrl).thumbnailUrl]
                    }
                    if position < queue.count - 1 { RowDivider(color: palette.dividerColor) }
                }
            } else {
            ForEach(queue.indices, id: \.self) { position in
                let song = queue[position]
                CollectionsSongRow(
                    song: numbered ? song : song.withFallbackArtwork(page.thumbnailUrl),
                    // The track's place on the release, not in what a filter or sort left.
                    trackNumber: numbered ? numbers[song.videoId] : nil,
                    subtitleColor: palette.onBackgroundVariantColor,
                    titleColor: palette.onBackgroundColor,
                    downloadedTint: downloadedTint,
                    activeTint: palette.accentColor,
                    matching: matching
                ) {
                    player.play(queue, startAt: position, source: source(page))
                } onMore: {
                    openSongMenu(song, page: page)
                }
                // An album's rows are numbered and draw no cover.
                .prefetchingCovers(after: position, in: numbered ? [] : queue) {
                    [$0.withFallbackArtwork(page.thumbnailUrl).thumbnailUrl]
                }
                if position < queue.count - 1 { RowDivider(color: palette.dividerColor) }
            }
            }
        }
    }

    // MARK: - Canvas

    private struct CanvasQuery: Equatable {
        let type: BrowseType
        let title: String
        let credit: String
        let enabled: Bool
        let spotifyFirst: Bool
    }

    /// The animated-canvas switch, with the player's Wi-Fi-only rule (Settings' "over cellular"
    /// switch) — a looping clip re-fetched on every loop is the same data cost on either page.
    private var canvasAllowed: Bool {
        CanvasPolicy.isAllowed(animatedCanvas: settings.animatedCanvas, canvasOverCellular: settings.canvasOverCellular,
                               network: model.network.status)
    }

    /// The credit line as the header shows it: the card's, or failing that the tracks' own artist.
    private func credit(of page: DetailPage) -> String {
        // Apple and Spotify look the release up by its artist, so the track's own credit is tried
        // first: the browse subtitle can pack the kind and the year in beside the name.
        if let artist = page.songs.value?.first(where: { !$0.artist.isEmpty })?.artist { return artist }
        let lines = DetailText.headerLines(subtitle: page.subtitle, type: page.type, trackCount: page.songs.value?.count ?? 0)
        return lines.credit
    }

    /// Animated cover art on the header, as the player has (DetailScreen.kt): albums only — a
    /// playlist's artwork is a collage, and nobody publishes a clip for one. Runs again when the
    /// credit fills in with the tracks, keeping a clip already playing if that pass finds nothing.
    private func loadCanvas(page: DetailPage) async {
        guard canvasAllowed, page.type == .album else {
            canvas = nil
            return
        }
        let credit = credit(of: page)
        // Nothing to search by until the header or the tracks have said whose album this is.
        guard !page.title.isEmpty, !credit.isEmpty else { return }
        let found = await store.service.albumCanvas(page.title, artist: credit, spotifyFirst: settings.prioritizeSpotifyCanvas)
        if let found { canvas = found }
    }

    // MARK: - Actions

    private func source(_ page: DetailPage) -> QueueSource {
        QueueSource(title: page.title, type: .browse, id: browseId)
    }

    private func closeSearch() {
        searching = false
        query = ""
        searchFocused = false
    }

    /// An album page's rows carry no album name of their own, so the page title is stamped on as
    /// they leave for the track menu or the download queue (MainActivity's `withAlbum`).
    private func withAlbum(_ song: Song, page: DetailPage) -> Song {
        guard page.type == .album, song.albumName == nil else { return song }
        var copy = song
        copy.albumName = page.title
        return copy
    }

    private func openSongMenu(_ song: Song, page: DetailPage) {
        guard !song.isUnresolvedSpotify else { return }
        model.router.present(.songActions(withAlbum(song, page: page)))
    }

    private func openPageMenu(page: DetailPage, songs: [Song]) {
        // A Spotify page's rows with no YouTube Music song can't be queued or downloaded.
        store.pageMenuContext = (browseId, songs.playable.map { withAlbum($0, page: page) })
        model.router.present(.browseActions(BrowseItem(browseId: browseId, title: page.title, subtitle: page.subtitle,
                                                       thumbnailUrl: page.thumbnailUrl, type: page.type)))
    }
}

/// The filter box under the header while the search circle is lit (DetailScreen.kt's
/// DetailSearchField): live rather than submit-on-enter, since the list is already in memory. Its
/// ✕ clears the text, or closes the search when there is nothing to clear.
struct DetailSearchField: View {
    @Binding var query: String
    var focused: FocusState<Bool>.Binding
    let palette: ArtworkPalette
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: AppSymbol.search)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(palette.onBackgroundVariantColor)
            TextField(L10n.searchThisList, text: $query)
                .font(CollectionsType.body)
                .foregroundStyle(palette.onBackgroundColor)
                .tint(palette.accentColor)
                .focused(focused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityIdentifier("detail.searchField")
            Button {
                if query.isEmpty { onClose() } else { query = "" }
            } label: {
                Image(systemName: AppSymbol.close)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.onBackgroundVariantColor)
                    .frame(width: 30, height: 30)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(query.isEmpty ? L10n.closeSearch : L10n.clearSearch)
        }
        .padding(.horizontal, 12)
        .frame(height: 46)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
        .padding(.horizontal, CollectionsMetrics.headerGutter)
        .padding(.bottom, 10)
    }
}

extension Song {
    /// A playlist row with no cover of its own borrows the page's.
    func withFallbackArtwork(_ fallback: String?) -> Song {
        guard thumbnailUrl == nil, let fallback else { return self }
        var copy = self
        copy.thumbnailUrl = fallback
        return copy
    }
}

/// The release's sleeve as a card: one picture, or the two-by-two collage a playlist's four
/// opening tracks make when the release has no art of its own.
/// The column headings of the desktop track table.
private struct DesktopTrackHeader: View {
    let palette: ArtworkPalette
    let showsCover: Bool

    var body: some View {
        HStack(spacing: 16) {
            Text("Song")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("Artist").frame(width: DesktopTrackRow.artistWidth, alignment: .leading)
            Text("Album").frame(width: DesktopTrackRow.albumWidth, alignment: .leading)
            Text("Time").frame(width: DesktopTrackRow.timeWidth, alignment: .trailing)
        }
        .font(CollectionsType.label)
        .foregroundStyle(palette.onBackgroundVariantColor)
        .padding(.horizontal, CollectionsMetrics.gutter)
        .padding(.top, 18)
        .padding(.bottom, 8)
        .accessibilityHidden(true)
    }
}

/// One line of the desktop track table: the sleeve (or the track's number on an album), the title,
/// the artist, the album and the running time, in the columns the heading names.
/// An album's row on the wide page: the number, the song with its artist underneath, the length
/// and the menu — `TrackList`'s album variant, which has no artist or album columns.
private struct DesktopAlbumRow: View {
    let song: Song
    let number: Int?
    let palette: ArtworkPalette
    let downloadedTint: Color?
    let activeTint: Color
    let onTap: () -> Void
    let onMore: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 14) {
            Text(number.map(String.init) ?? "")
                .font(CollectionsType.bodySmall.monospacedDigit())
                .foregroundStyle(palette.onBackgroundVariantColor)
                .frame(width: 28, alignment: .trailing)
            VStack(alignment: .leading, spacing: 1) {
                ExplicitSongTitle(song: song, font: CollectionsType.title, color: palette.onBackgroundColor)
                Text(song.artist)
                    .font(CollectionsType.bodySmall)
                    .foregroundStyle(palette.onBackgroundVariantColor)
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
            DownloadedBadge(videoId: song.videoId, tint: downloadedTint ?? palette.accentColor)
            Text(song.durationText ?? "")
                .font(CollectionsType.bodySmall.monospacedDigit())
                .foregroundStyle(palette.onBackgroundVariantColor)
                .frame(width: 56, alignment: .trailing)
            Button {
                Haptics.shared.play(.tap)
                onMore()
            } label: {
                Image(systemName: AppSymbol.more)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.onBackgroundVariantColor)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(hovering ? 1 : 0.45)
            .accessibilityLabel(L10n.more)
        }
        .padding(.horizontal, 40)
        .frame(height: 52)
        .background(hovering ? palette.onBackgroundColor.opacity(0.05) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture { Haptics.shared.play(.tap); onTap() }
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(DetailText.songRowLabel(song))
    }
}

private struct DesktopTrackRow: View {
    static let artistWidth: CGFloat = 180
    static let albumWidth: CGFloat = 220
    static let timeWidth: CGFloat = 56

    let song: Song
    let number: Int?
    let showsCover: Bool
    let album: String
    let palette: ArtworkPalette
    let downloadedTint: Color?
    let activeTint: Color
    let onTap: () -> Void
    let onMore: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            HStack(spacing: 10) {
                if showsCover {
                    ArtworkImage(song: song, pixels: ArtworkSize.row, cornerRadius: 6)
                        .artworkFrame(40, cornerRadius: 6)
                } else if let number {
                    Text("\(number)")
                        .font(CollectionsType.bodySmall.monospacedDigit())
                        .foregroundStyle(palette.onBackgroundVariantColor)
                        .frame(width: 28, alignment: .trailing)
                }
                ExplicitSongTitle(song: song, font: CollectionsType.title, color: palette.onBackgroundColor)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(song.artist)
                .font(CollectionsType.bodySmall)
                .foregroundStyle(palette.onBackgroundVariantColor)
                .lineLimit(1)
                .frame(width: Self.artistWidth, alignment: .leading)

            Text(album)
                .font(CollectionsType.bodySmall)
                .foregroundStyle(palette.onBackgroundVariantColor)
                .lineLimit(1)
                .frame(width: Self.albumWidth, alignment: .leading)

            DownloadedBadge(videoId: song.videoId, tint: downloadedTint ?? palette.accentColor)
            Text(song.durationText ?? "")
                .font(CollectionsType.bodySmall.monospacedDigit())
                .foregroundStyle(palette.onBackgroundVariantColor)
                .frame(width: Self.timeWidth, alignment: .trailing)
            Button {
                Haptics.shared.play(.tap)
                onMore()
            } label: {
                Image(systemName: AppSymbol.more)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.onBackgroundVariantColor)
                    .frame(width: 28, height: 28)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.more)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, CollectionsMetrics.gutter)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .onLongPressGesture(minimumDuration: 0.4) { Haptics.shared.play(.tap); onMore() }
        .modifier(SongRowAccessibility(song: song, isCurrent: false, onTap: onTap, onMore: onMore))
    }
}

struct ReleaseSleeve: View {
    let artwork: String?
    let collage: [String]
    var canvas: CanvasArtwork?

    var body: some View {
        GeometryReader { proxy in
            let side = proxy.size.width
            if collage.count >= 4 {
                VStack(spacing: 0) {
                    HStack(spacing: 0) { tile(collage[0], size: side / 2); tile(collage[1], size: side / 2) }
                    HStack(spacing: 0) { tile(collage[2], size: side / 2); tile(collage[3], size: side / 2) }
                }
            } else if let artwork, !artwork.isEmpty {
                // The card is 300pt wide, so a 120-pixel playlist thumbnail was being stretched
                // five times its own size. Ask the CDN for the size the card is drawn at.
                AsyncImage(url: Artwork.resized(artwork, to: 640).flatMap(URL.init(string:))) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.white.opacity(0.08)
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
                .clipped()
                .overlay {
                    // The release's looping clip sits over the still, as on the desktop's album
                    // header: the cover is what shows until the first frame, and after it.
                    if let canvas {
                        PlayerCanvasView(canvas: canvas, isPlaying: true)
                            .allowsHitTesting(false)
                            .accessibilityIdentifier("detail.canvas")
                    }
                }
            } else {
                Color.white.opacity(0.08)
            }
        }
    }

    @ViewBuilder
    private func tile(_ url: String, size: CGFloat) -> some View {
        AsyncImage(url: Artwork.resized(url, to: 400).flatMap(URL.init(string:))) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Color.white.opacity(0.08)
        }
        .frame(width: size, height: size)
        .clipped()
    }
}
