import SwiftUI
import BitChordCore

struct RootTabView: View {
    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var router = router
        TabView(selection: $router.tab) {
            HomeView()
                .tabItem { Label(L10n.home, systemImage: "house.fill") }
                .tag(AppTab.home)

            SearchView()
                .tabItem { Label(L10n.search, systemImage: "magnifyingglass") }
                .tag(AppTab.search)

            LibraryView()
                .tabItem { Label(L10n.library, systemImage: "music.note.list") }
                .tag(AppTab.library)

            RadioView()
                .tabItem { Label(L10n.radio, systemImage: "dot.radiowaves.left.and.right") }
                .tag(AppTab.radio)
        }
        .tint(settings.accentColor)
        .sheet(item: $router.sheet) { destination in
            switch destination {
            case .songActions(let song):
                SongActionsSheet(song: song, model: model)
                    .environment(player)
                    .presentationDetents([.medium, .large])
            case .addPlaylist(let song):
                AddToPlaylistSheet(song: song)
            case .share(let song):
                ShareSheet(song: song)
            case .createPlaylist:
                CreatePlaylistSheet()
            case .playlistDetail(let playlist):
                PlaylistDetailView(playlist: playlist)
            case .albumDetail(let album):
                AlbumDetailView(album: album)
            case .artistDetail(let artist):
                ArtistDetailView(artist: artist)
            }
        }
        .fullScreenCover(item: $router.fullScreen) { destination in
            switch destination {
            case .nowPlaying:
                NowPlayingScreen()
            case .videoPlayer:
                VideoPlayerScreen()
            }
        }
        .overlay(alignment: .bottom) {
            if player.currentSong != nil && router.fullScreen == nil {
                MiniPlayerBar()
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }
        }
    }
}
