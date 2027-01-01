import BitChordCore
import SwiftUI

// Ports the scaffold of MainActivity.kt: four tabs (FloatingBottomBar), each with its own page
// stack, the mini player riding above the tab bar, the queue-action toast, sheets over everything,
// and Now Playing rising from the mini player.

/// The app's tab shell.
struct RootTabView: View {
    @Environment(AppRouter.self) private var router
    @Environment(PlayerController.self) private var player
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(LikeState.self) private var likeState
    @Environment(SearchHistory.self) private var searchHistory
    @Environment(\.locale) private var locale
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var downloadsReady = false

    var body: some View {
        @Bindable var router = router
        TabView(selection: tabSelection) {
            ForEach(AppTab.allCases) { tab in
                TabStack(tab: tab)
                    .tabItem { Label(tab.title, systemImage: tab.symbol) }
                    .tag(tab)
            }
        }
        .sheet(item: $router.sheet) { sheet in
            presented(SheetDestination(sheet: sheet))
        }
        .fullScreenCover(isPresented: router.nowPlaying.presentation) {
            // Not themed: the player is always dark, and a forced Light theme from here would
            // compete with its own `.preferredColorScheme(.dark)`.
            presented(NowPlayingScreen(), themed: false)
                // The tabs stay drawn under the player, so pulling it down shows them.
                .presentationBackground(.clear)
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height + $0.safeAreaInsets.top + $0.safeAreaInsets.bottom }) {
            router.nowPlaying.travel = $0
        }
        .onChange(of: player.currentSong == nil) { _, nothingLoaded in
            // The queue was cleared under an open player, so the sheet must close too.
            if nothingLoaded { router.dismissNowPlaying() }
        }
        .onAppear {
            downloadsReady = true
        }
    }

    private func presented<Content: View>(_ content: Content, themed: Bool = true) -> some View {
        content
            .environment(router)
            .environment(player)
            .environment(model)
            .environment(settings)
            .environment(likeState)
            .environment(searchHistory)
            .environment(downloadsReady)
            .modifier(AppThemeModifier(enabled: themed))
    }

    private var tabSelection: Binding<AppTab> {
        Binding(
            get: { router.selectedTab },
            set: { router.selectTab($0) }
        )
    }
}

/// The view for a sheet.
struct SheetDestination: View {
    let sheet: AppSheet
    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player

    var body: some View {
        switch sheet {
        case .songActions(let song):
            SongActionsSheet(song: song, model: model)
                .environment(player)
                .presentationDetents([.medium, .large])
        case .browseActions(let item):
            BrowseActionsSheet(item: item)
                .presentationDetents([.medium, .large])
        case .playlistPicker(let songs):
            PlaylistPickerSheet(songs: songs)
                .presentationDetents([.medium, .large])
        case .queue:
            QueueSheet()
                .presentationDetents([.medium, .large])
        case .search:
            SearchSheet()
                .presentationDetents([.large])
        case .settings:
            SettingsSheet()
                .presentationDetents([.large])
        case .downloads:
            DownloadsSheet()
                .presentationDetents([.large])
        case .connect:
            ConnectSheet()
                .presentationDetents([.large])
        case .backup:
            BackupSheet()
                .presentationDetents([.large])
        case .karaoke:
            KaraokeSheet()
                .presentationDetents([.large])
        case .automix:
            AutomixSheet()
                .presentationDetents([.large])
        case .radio:
            RadioSheet()
                .presentationDetents([.large])
        case .artist(let artist):
            ArtistSheet(artist: artist)
                .presentationDetents([.large])
        case .album(let album):
            AlbumSheet(album: album)
                .presentationDetents([.large])
        case .playlist(let playlist):
            PlaylistSheet(playlist: playlist)
                .presentationDetents([.large])
        case .genre(let genre):
            GenreSheet(genre: genre)
                .presentationDetents([.large])
        case .mood(let mood):
            MoodSheet(mood: mood)
                .presentationDetents([.large])
        case .topPicks:
            TopPicksSheet()
                .presentationDetents([.large])
        case .history:
            HistorySheet()
                .presentationDetents([.large])
        case .favorites:
            FavoritesSheet()
                .presentationDetents([.large])
        case .listeningTogether:
            ListeningTogetherSheet()
                .presentationDetents([.large])
        }
    }
}

private struct TabStack: View {
    let tab: AppTab
    @Environment(AppRouter.self) private var router
    @Environment(PlayerController.self) private var player
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(LikeState.self) private var likeState
    @Environment(SearchHistory.self) private var searchHistory

    var body: some View {
        NavigationStack(path: $router.paths[tab]) {
            tabContent
                .navigationDestination(for: Route.self) { route in
                    RouteDestination(route: route)
                }
        }
        .environment(router)
        .environment(player)
        .environment(model)
        .environment(settings)
        .environment(likeState)
        .environment(searchHistory)
    }

    @ViewBuilder private var tabContent: some View {
        switch tab {
        case .home: HomeView()
        case .search: SearchView()
        case .library: LibraryView()
        case .more: MoreView()
        }
    }
}

private struct RouteDestination: View {
    let route: Route
    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player

    var body: some View {
        switch route {
        case .artist(let artist): ArtistDetailView(artist: artist)
        case .album(let album): AlbumDetailView(album: album)
        case .playlist(let playlist): PlaylistDetailView(playlist: playlist)
        case .genre(let genre): GenreDetailView(genre: genre)
        case .mood(let mood): MoodDetailView(mood: mood)
        case .radio(let station): RadioDetailView(station: station)
        case .topPicks: TopPicksView()
        case .history: HistoryView()
        case .favorites: FavoritesView()
        case .downloads: DownloadsView()
        case .connect: ConnectView()
        case .backup: BackupView()
        case .karaoke: KaraokeView()
        case .automix: AutomixView()
        case .listeningTogether: ListeningTogetherView()
        }
    }
}
