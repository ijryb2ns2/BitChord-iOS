import SwiftUI

/// The destination shown when a tab item is selected.
struct RouteDestination: View {
    let route: AppRoute

    var body: some View {
        switch route {
        case .home:
            HomeView()
        case .search:
            SearchView()
        case .library:
            LibraryView()
        case .downloads:
            DownloadsView()
        case .settings:
            SettingsView()
        }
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
        case .playlistActions(let playlist):
            PlaylistActionsSheet(playlist: playlist, model: model)
                .presentationDetents([.medium])
        case .albumActions(let album):
            AlbumActionsSheet(album: album, model: model)
                .presentationDetents([.medium])
        case .artistActions(let artist):
            ArtistActionsSheet(artist: artist, model: model)
                .presentationDetents([.medium])
        case .connect:
            ConnectSheet(model: model)
                .presentationDetents([.large])
        case .backup:
            BackupSheet(model: model)
                .presentationDetents([.large])
        case .karaoke:
            KaraokeSheet(model: model)
                .presentationDetents([.large])
        case .queue:
            QueueSheet(player: player)
                .presentationDetents([.medium, .large])
        case .lyrics:
            LyricsSheet(player: player)
                .presentationDetents([.medium, .large])
        }
    }
}

/// The root tab bar and its global sheets.
struct RootTabView: View {
    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player
    @State private var selectedTab: AppRoute = .home

    var body: some View {
        TabView(selection: $selectedTab) {
            ForEach(AppRoute.allCases, id: \.self) { route in
                RouteDestination(route: route)
                    .tabItem {
                        Label(route.title, systemImage: route.systemImage)
                    }
                    .tag(route)
            }
        }
        .tint(.accentColor)
        .sheet(item: $model.activeSheet) { sheet in
            SheetDestination(sheet: sheet)
        }
        .onChange(of: model.activeSheet) { _, newValue in
            if newValue == nil { model.dismissSheet() }
        }
    }
}
