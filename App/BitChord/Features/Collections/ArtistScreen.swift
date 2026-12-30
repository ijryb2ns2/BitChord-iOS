import BitChordCore
import Canvas
import InnerTube
import PlaybackQueue
import SwiftUI
import Theming

/// An artist page (ports ui/screens/DetailScreen.kt's artist half, placed the way MainActivity.kt
/// places it).
///
/// The photo across the top with the name under it; the subscriber and monthly-listener chips;
/// Subscribe (signed in, where the header offers it), the labelled Play pill and Shuffle; "About the
/// artist"; Top songs — up to twenty, paged sideways four to a column; then each release shelf
/// (Albums, Singles & EPs…) capped at five cards with "Show all" opening the whole shelf as a grid.
struct ArtistScreen: View {
    let browseId: String
    let seed: BrowseItem?

    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @State private var opened = false
    /// Whether the name has gone under the bar, read only by ``DetailBar``.
    @State private var bar = DetailBarState()
    @State private var activeShelf: HomeShelf?

    /// The artist's own handwriting, when a signature server is named and answers with something
    /// drawable. Nil is the ordinary case: no server, no signature, or an SVG-only strip.
    @State private var signature: ArtistSignature?
    /// Apple Music's own header for this artist — picture, lettering, looping clip — when the page
    /// answered with one. Nil is the ordinary case offline and for artists Apple doesn't catalogue.
    @State private var appleArt: AppleArtistArt?
    private let signatureClient = ArtistSignatureClient()

    /// Fetched once per artist page, keyed by the name the header shows. The client caches, so
    /// revisiting a page costs nothing.
    private func loadSignature() async {
        guard let base = ArtistSignatureClient.effectiveBase(
            enabled: settings.artistSignatureEnabled, raw: settings.artistSignatureBaseURL
        ) else {
            signature = nil
            return
        }
        let found = await signatureClient.signature(for: page.title, base: base)
        signature = found?.isDrawable == true ? found : nil
    }

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }

    /// The page's shelves minus the ones the listener switched off. A shelf whose cards are
    /// pictures is dropped whole rather than filtered card by card: keeping the heading with no
    /// cards under it reads worse than no section at all.
    private var visibleShelves: [HomeShelf] {
        let shelves = page.sections
        guard !settings.artistVideos else { return shelves }
        return shelves.filter { shelf in !shelf.items.contains { $0.isVideo == true } }
    }

    private var page: DetailPage {
        store.page(browseId) ?? DetailPage(
            browseId: browseId, title: seed?.title ?? "", subtitle: seed?.subtitle ?? "",
            thumbnailUrl: seed?.thumbnailUrl, songs: .loading, type: .artist
        )
    }

    var body: some View {
        let page = page
        ArtworkPaletteReader(artwork: page.thumbnailUrl) { palette in
            GeometryReader { proxy in
                content(page: page, palette: palette, size: proxy.size, topInset: proxy.safeAreaInsets.top)
            }
            // Outside the scroll view, on a view that keeps the safe area: its origin is the bar's
            // bottom edge, where the name hands over (DetailTitleHandOff).
            .coordinateSpace(name: "artist")
            .background(ArtworkWash(palette: palette))
            .navigationDestination(item: $activeShelf) { shelf in
                ArtistShelfGridPage(shelf: shelf, palette: palette, onOpen: open, onLongPress: longPress)
                    .navigationTitle(shelf.title)
            }
        }
        .modifier(DetailBar(state: bar, title: page.title))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard !opened else { return }
            opened = true
            await store.openPage(browseId, seed: seed, type: .artist)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.artist")
    }

    @ViewBuilder
    private func content(page: DetailPage, palette: ArtworkPalette, size: CGSize, topInset: CGFloat) -> some View {
        let artHeight = detailArtHeight(size: size, topInset: topInset, isArtist: true)
        let songs = page.songs.value ?? []
        // The desktop page (ArtistPage.tsx) is a different page from the phone's once there is room
        // for it: a 1165:604 banner instead of the phone's near-square photo, Latest Release and Top
        // Songs side by side under it, and About last.
        let wide = size.width >= 700
        ScrollView {
            // The header outside the lazy stack, so its scroll reading survives it going out of
            // sight (see AlbumPlaylistScreen).
            VStack(spacing: 0) {
            if wide {
                desktopHero(page: page, palette: palette, width: size.width, viewport: size.height, songs: songs)
            } else {
                header(page: page, palette: palette, artHeight: artHeight)
            }
            LazyVStack(spacing: 0) {
                if wide {
                    desktopActions(page: page, songs: songs, palette: palette)
                    if !songs.isEmpty {
                        topTier(page: page, songs: songs, palette: palette, width: size.width)
                    }
                    songsState(page: page, palette: palette, width: size.width, includeTopSongs: false)
                    ForEach(Array(visibleShelves.enumerated()), id: \.offset) { _, shelf in
                        releaseShelf(shelf, palette: palette)
                            .padding(.top, 26)
                    }
                    if let description = page.description, !description.isEmpty {
                        AboutSection(title: L10n.aboutArtist, text: description, palette: palette)
                            .padding(.top, 8)
                    }
                } else {
                if page.subscriberCountText != nil || page.monthlyListenerCount != nil {
                    statsRow(page: page, palette: palette)
                }
                if !songs.isEmpty {
                    actionRow(page: page, palette: palette, songs: songs)
                        // Halved when About follows directly; its own top inset makes up the rest.
                        .padding(.bottom, (page.description ?? "").isEmpty ? 22 : 11)
                }
                if let description = page.description, !description.isEmpty {
                    AboutSection(title: L10n.aboutArtist, text: description, palette: palette)
                }
                songsState(page: page, palette: palette, width: size.width)
                // A Videos shelf is drawn only while the switch is on. Every other shelf here holds
                // no video cards, so this filter costs them nothing.
                ForEach(Array(visibleShelves.enumerated()), id: \.offset) { _, shelf in
                    releaseShelf(shelf, palette: palette)
                        .padding(.top, 22)
                }
                }
            }
            }
        }
        .collectionsListBottomInset()
        .task(id: page.title) {
            await loadSignature()
            appleArt = await AppleArtistArtLoader.shared.art(for: page.title)
        }
        .ignoresSafeArea(edges: .top)
    }

    private func header(page: DetailPage, palette: ArtworkPalette, artHeight: CGFloat) -> some View {
        ZStack(alignment: .bottom) {
            DetailArtworkHeaderBackground(artwork: page.thumbnailUrl, palette: palette, artHeight: artHeight,
                                          reduceBlur: settings.reduceDynamicBlur)
            VStack(spacing: 4) {
            if let signature {
                AsyncImage(url: signature.imageURL) { image in
                    image.resizable().scaledToFit()
                } placeholder: {
                    Color.clear
                }
                // Capped short and narrow: a signature reads as ink under the name, not as a
                // second portrait. The strip's own aspect decides the width within that cap.
                .frame(maxWidth: 240)
                .frame(height: min(44, 240 / max(signature.aspect, 1)))
                .accessibilityHidden(true)
            } else if let logo = appleArt?.logoUrl, let url = URL(string: logo) {
                // Apple's own transparent title artwork, drawn where the name would be — the same
                // picture the desktop draws over its hero.
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFit()
                } placeholder: {
                    Color.clear
                }
                .aspectRatio(CGFloat(appleArt?.logoAspect ?? 1), contentMode: .fit)
                .frame(maxWidth: 260, maxHeight: 52)
                .accessibilityLabel(page.title)
            }
            Text(page.title)
                .font(CollectionsType.display)
                .foregroundStyle(palette.onBackgroundColor)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .modifier(DetailTitleHandOff(state: bar, space: "artist", active: artHeight > 0))
                .padding(.horizontal, CollectionsMetrics.headerGutter)
                .padding(.top, 14)
                // Half the top inset: the chips (or the actions) sit closer under the name than the
                // name sits under the photo.
                .padding(.bottom, 7)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("detail.title")
            }
        }
    }

    // MARK: - Desktop page

    /// The wide page follows `ArtistPage.tsx`: a 1165:604 banner melting into the page, the artist's
    /// lettering (or the name) and one 56pt Play circle at its foot, then Latest Release beside
    /// Top Songs, the shelves, and About last. The phone keeps the near-square photo it had.
    private func desktopHero(page: DetailPage, palette: ArtworkPalette, width: CGFloat,
                             viewport: CGFloat, songs: [Song]) -> some View {
        // PC's banner is 1165×604 and its frame is bounded: 340pt at the smallest, 704pt or 82%
        // of the window at the tallest.
        let height = min(max(width / (1165.0 / 604.0), 340), min(704, viewport * 0.82))
        let heroPhoto = appleArt?.heroUrl ?? page.thumbnailUrl
        let motion = appleArt?.motionUrl.flatMap(URL.init(string:))
        return ZStack(alignment: .bottom) {
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .overlay {
                    if let motion {
                        // Apple's Mac/TV header loop, the thing the desktop plays instead of a still.
                        AppleArtistHeroVideo(url: motion)
                    } else {
                        AsyncImage(url: URL(string: heroPhoto ?? "")) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            palette.backgroundColor
                        }
                    }
                }
                .clipped()
                .accessibilityHidden(true)

            // The photo melts into the page tint: transparent down to 42%, then the page's own
            // colour, exactly where the PC hero's bottom gradient lands.
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.40),
                    .init(color: palette.backgroundColor.opacity(0.55), location: 0.76),
                    .init(color: palette.backgroundColor, location: 1),
                ],
                startPoint: .top, endPoint: .bottom
            )
            .allowsHitTesting(false)

            VStack(spacing: 10) {
                if let logo = appleArt?.logoUrl, let url = URL(string: logo) {
                    AsyncImage(url: url) { image in
                        image.resizable().scaledToFit()
                    } placeholder: {
                        Color.clear
                    }
                    .aspectRatio(CGFloat(appleArt?.logoAspect ?? 1), contentMode: .fit)
                    .frame(maxWidth: min(width * 0.56, 560), maxHeight: 120)
                    .accessibilityLabel(page.title)
                } else {
                    Text(page.title)
                        .font(CollectionsType.display)
                        .foregroundStyle(palette.onBackgroundColor)
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                }
                if let audience = audienceLine(page) {
                    Text(audience)
                        .font(CollectionsType.label)
                        .foregroundStyle(palette.onBackgroundVariantColor)
                        .lineLimit(1)
                }
                if !songs.isEmpty {
                    PlayPill(iconOnly: true, size: 56) {
                        player.play(songs, startAt: 0, source: source(page))
                    }
                    .padding(.top, 4)
                    .accessibilityIdentifier("artist.play")
                }
            }
            .padding(.horizontal, CollectionsMetrics.headerGutter)
            .padding(.bottom, 24)
        }
        .frame(maxWidth: .infinity)
    }

    /// PC's hero carries no subscribe button; the phone's pair instead sit just under it so a
    /// signed-in listener can still subscribe and shuffle on the wide page.
    @ViewBuilder
    private func desktopActions(page: DetailPage, songs: [Song], palette: ArtworkPalette) -> some View {
        let subscription = store.service.isSignedIn ? page.subscription : nil
        if !songs.isEmpty || subscription != nil {
            HStack(spacing: 12) {
                if let subscription {
                    CircleIconButton(symbol: subscription.subscribed ? AppSymbol.check : AppSymbol.plus,
                                     label: subscription.subscribed ? L10n.unsubscribe : L10n.subscribe,
                                     size: 46,
                                     haptic: subscription.subscribed ? .toggleOff : .toggleOn,
                                     identifier: "artist.subscribe") {
                        Task { await store.toggleSubscription(browseId) }
                    }
                }
                CircleIconButton(symbol: AppSymbol.shuffle, label: L10n.shuffle, size: 46, haptic: .resume,
                                 identifier: "detail.shuffle") {
                    player.shufflePlay(songs, source: source(page))
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 18)
        }
    }

    /// Latest Release and Top Songs, laid out the way PC lays them out: a 196pt sleeve with its
    /// year-and-title column beside a four-row Top Songs grid, scrolling sideways together.
    private func topTier(page: DetailPage, songs: [Song], palette: ArtworkPalette, width: CGFloat) -> some View {
        let top = CollectionsLimits.topSongs(of: songs)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 28) {
                if let release = latestRelease(page) {
                    latestReleaseCard(release, palette: palette, page: page)
                }
                if !top.isEmpty {
                    topSongsGrid(top, page: page, palette: palette, columnWidth: width >= 1000 ? 330 : 300)
                }
            }
            .padding(.horizontal, CollectionsMetrics.gutter)
            .padding(.top, 30)
        }
        .scrollTargetBehavior(.viewAligned)
        .padding(.bottom, 4)
    }

    private func latestReleaseCard(_ item: ShelfItem, palette: ArtworkPalette, page: DetailPage) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Latest Release")
                .font(CollectionsType.headline)
                .foregroundStyle(palette.onBackgroundColor)
                .accessibilityAddTraits(.isHeader)
            HStack(alignment: .top, spacing: 14) {
                ArtworkImage(item.thumbnailUrl, pixels: 800, cornerRadius: 16)
                    .frame(width: 196, height: 196)
                    .clipShape(.rect(cornerRadius: 16))
                VStack(alignment: .leading, spacing: 3) {
                    if !item.subtitle.isEmpty {
                        Text(item.subtitle)
                            .font(CollectionsType.label)
                            .foregroundStyle(palette.onBackgroundVariantColor)
                            .lineLimit(1)
                    }
                    Text(item.title)
                        .font(CollectionsType.title)
                        .foregroundStyle(palette.onBackgroundColor)
                        .lineLimit(2)
                }
                .frame(width: 168, alignment: .leading)
            }
            .contentShape(.rect)
            .onTapGesture {
                if let route = Self.route(for: item) { model.router.open(route) }
            }
        }
        .frame(width: 196 + 14 + 168, alignment: .leading)
    }

    private func topSongsGrid(_ top: [Song], page: DetailPage, palette: ArtworkPalette,
                              columnWidth: CGFloat) -> some View {
        let rows = Array(repeating: GridItem(.fixed(60), spacing: 0, alignment: .topLeading), count: 4)
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L10n.topSongs)
                    .font(CollectionsType.headline)
                    .foregroundStyle(palette.onBackgroundColor)
                    .accessibilityAddTraits(.isHeader)
            }
            LazyHGrid(rows: rows, spacing: 18) {
                ForEach(top, id: \.videoId) { song in
                    CompactSongRow(song: song, palette: palette) {
                        player.play(top, startAt: top.firstIndex(of: song) ?? 0, source: source(page))
                    } onMore: {
                        model.router.present(.songActions(song))
                    }
                    .frame(width: columnWidth)
                }
            }
            .accessibilityIdentifier("artist.topSongs")
        }
    }

    @ViewBuilder
    private func songsState(page: DetailPage, palette: ArtworkPalette, width: CGFloat,
                            includeTopSongs: Bool = true) -> some View {
        switch page.songs {
        case .loading:
            VStack(alignment: .leading, spacing: 0) {
                ForEach(0..<4, id: \.self) { _ in SongRowSkeleton() }
                ShelfSkeleton()
            }
        case .error(let message):
            MessageState(message: message, textColor: palette.onBackgroundVariantColor)
        case .success(let all):
            if includeTopSongs {
                topSongs(CollectionsLimits.topSongs(of: all), page: page, palette: palette, width: width)
            }
        }
    }

    /// The newest release on the page: PC's `pickLatestRelease`, reading a four-digit year out of
    /// the card's subtitle and keeping the largest. Albums win over playlists, as there.
    private func latestRelease(_ page: DetailPage) -> ShelfItem? {
        let cards = page.sections.flatMap(\.items).filter { $0.browseId != nil }
        let albums = cards.filter { item in
            guard let id = item.browseId else { return false }
            return BrowseType.of(browseId: id, fallback: .album) == .album
        }
        let candidates = albums.isEmpty ? cards : albums
        func year(_ text: String) -> Int {
            let digits = text.split(whereSeparator: { !$0.isNumber })
            for run in digits where run.count == 4 {
                if let value = Int(run), (1900...2100).contains(value) { return value }
            }
            return -1
        }
        return candidates.max { year($0.subtitle) < year($1.subtitle) }
    }

    private func audienceLine(_ page: DetailPage) -> String? {
        var parts: [String] = []
        if let subscribers = page.subscriberCountText {
            parts.append(L10n.subscribers(DetailText.leadingNumber(subscribers)))
        }
        if let listeners = page.monthlyListenerCount {
            parts.append(L10n.monthlyListeners(DetailText.leadingNumber(listeners)))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func statsRow(page: DetailPage, palette: ArtworkPalette) -> some View {
        HStack(spacing: 8) {
            if let subscribers = page.subscriberCountText {
                StatChip(symbol: "person.fill", text: L10n.subscribers(DetailText.leadingNumber(subscribers)), palette: palette)
            }
            if let listeners = page.monthlyListenerCount {
                StatChip(symbol: "waveform", text: L10n.monthlyListeners(DetailText.leadingNumber(listeners)), palette: palette)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, CollectionsMetrics.gutter)
        .padding(.bottom, 14)
    }

    private func actionRow(page: DetailPage, palette: ArtworkPalette, songs: [Song]) -> some View {
        let subscription = store.service.isSignedIn ? page.subscription : nil
        return HStack(spacing: 10) {
            // Subscribing sits where saving does on a release, with the same pair of icons.
            if let subscription {
                CircleIconButton(symbol: subscription.subscribed ? AppSymbol.check : AppSymbol.plus,
                                 label: subscription.subscribed ? L10n.unsubscribe : L10n.subscribe,
                                 haptic: subscription.subscribed ? .toggleOff : .toggleOn, identifier: "artist.subscribe") {
                    Task { await store.toggleSubscription(browseId) }
                }
            }
            PlayPill {
                player.play(songs, startAt: 0, source: source(page))
            }
            CircleIconButton(symbol: AppSymbol.shuffle, label: L10n.shuffle, haptic: .resume, identifier: "detail.shuffle") {
                player.shufflePlay(songs, source: source(page))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, CollectionsMetrics.headerGutter)
    }

    /// Twenty songs at most, four to a column, paged sideways so the release shelves stay in reach.
    private func topSongs(_ top: [Song], page: DetailPage, palette: ArtworkPalette, width: CGFloat) -> some View {
        let columns = CollectionsLimits.columns(of: top)
        // Track columns leave the next one peeking in, the cue that the grid pages sideways.
        let columnWidth = max(min(width - CollectionsMetrics.gutter * 2 - 36, 420), 240)
        return VStack(alignment: .leading, spacing: 0) {
            DetailSectionHeading(title: L10n.topSongs, palette: palette)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                        VStack(spacing: 0) {
                            ForEach(column, id: \.videoId) { song in
                                CompactSongRow(song: song, palette: palette) {
                                    player.play(top, startAt: top.firstIndex(of: song) ?? 0, source: source(page))
                                } onMore: {
                                    model.router.present(.songActions(song))
                                }
                            }
                        }
                        .frame(width: columnWidth)
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, CollectionsMetrics.gutter)
            }
            .scrollTargetBehavior(.viewAligned)
            .accessibilityIdentifier("artist.topSongs")
        }
    }

    private func releaseShelf(_ shelf: HomeShelf, palette: ArtworkPalette) -> some View {
        let (items, canShowAll) = CollectionsLimits.releaseRow(shelf.items)
        return VStack(alignment: .leading, spacing: 0) {
            DetailSectionHeading(title: shelf.title, palette: palette, onShowAll: canShowAll ? { activeShelf = shelf } : nil)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        SectionCard(item: item, palette: palette)
                            .onTapGesture { open(item) }
                            .onLongPressGesture(minimumDuration: 0.4) { longPress(item) }
                    }
                }
                .padding(.horizontal, CollectionsMetrics.gutter)
            }
        }
    }

    private func source(_ page: DetailPage) -> QueueSource {
        QueueSource(title: page.title, type: .browse, id: browseId)
    }

    private func open(_ item: ShelfItem) {
        // A videos shelf's card is a picture, not a page: its browse id is a watch id, and asking
        // the detail screen to open it found no album to draw and did nothing. Play it, and bring
        // the player up, the way tapping a video anywhere else does.
        switch item.cardAction {
        case .play(let song):
            player.play([song], startAt: 0, source: QueueSource(title: item.title, type: .browse,
                                                                id: item.browseId ?? item.videoId ?? ""))
            model.router.nowPlaying.open()
        case .open(let route):
            model.router.open(route)
        case .none:
            break
        }
    }

    /// Where a card on an artist page goes (MainActivity's `onSectionItemClick`): opened as an album
    /// unless its id says otherwise — `openDetail` runs the id through `browseTypeOf` first, so a
    /// "Fans might also like" artist or a "Featured on" playlist opens as what it is.
    static func route(for item: ShelfItem) -> AppRoute? {
        guard let id = item.browseId, !id.isEmpty else { return nil }
        let seed = BrowseItem(browseId: id, title: item.title, subtitle: item.subtitle, thumbnailUrl: item.thumbnailUrl,
                              type: BrowseType.of(browseId: id, fallback: .album))
        return AppRoute.browse(id, seed: seed)
    }

    /// Holding a card: the release's menu, the same one every shelf opens; an artist card gets none.
    private func longPress(_ item: ShelfItem) {
        guard let browse = item.asBrowseItem(), browse.type != .artist else { return }
        Haptics.shared.play(.tap)
        model.router.present(.browseActions(browse))
    }
}

/// "1.2M subscribers" / "3.4M monthly listeners" (DetailScreen.kt's StatChip).
private struct StatChip: View {
    let symbol: String
    let text: String
    let palette: ArtworkPalette

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
            Text(text).font(CollectionsType.label).lineLimit(1).minimumScaleFactor(0.75)
        }
        .foregroundStyle(palette.onBackgroundVariantColor)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

/// A release shelf's "Show all" (DetailScreen.kt's ArtistShelfGridPage): the whole shelf as a grid,
/// on the page's own background.
struct ArtistShelfGridPage: View {
    let shelf: HomeShelf
    let palette: ArtworkPalette
    let onOpen: (ShelfItem) -> Void
    let onLongPress: (ShelfItem) -> Void

    var body: some View {
        GeometryReader { proxy in
            let available = proxy.size.width - CollectionsMetrics.gutter * 2
            let count = CollectionsMetrics.gridColumns(available: available)
            let columns = Array(repeating: GridItem(.flexible(), spacing: CollectionsMetrics.gridSpacing, alignment: .top), count: count)
            ScrollView {
                LazyVGrid(columns: columns, spacing: 20) {
                    ForEach(Array(shelf.items.enumerated()), id: \.offset) { _, item in
                        SectionCard(item: item, palette: palette, width: nil)
                            .onTapGesture { onOpen(item) }
                            .onLongPressGesture(minimumDuration: 0.4) { onLongPress(item) }
                    }
                }
                .padding(.horizontal, CollectionsMetrics.gutter)
                .padding(.vertical, 16)
            }
            .collectionsListBottomInset()
        }
        .background(palette.backgroundColor.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.artistShelf")
    }
}
