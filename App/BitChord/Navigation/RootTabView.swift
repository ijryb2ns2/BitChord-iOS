import SwiftUI

struct RootTabView: View {
    @Environment(AppModel.self) private var model
    @Environment(NavigationRouter.self) private var router
    @Environment(ToastCenter.self) private var toast
    @Environment(SheetDismissal.self) private var dismiss
    @State private var selectedTab: Tab = .home

    enum Tab: Hashable {
        case home, search, library, downloads, settings
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            HomeScreen()
                .tabItem { Label(L10n.tr("home"), systemImage: "house") }
                .tag(Tab.home)
            SearchScreen()
                .tabItem { Label(L10n.tr("search"), systemImage: "magnifyingglass") }
                .tag(Tab.search)
            LibraryScreen()
                .tabItem { Label(L10n.tr("library"), systemImage: "music.note.list") }
                .tag(Tab.library)
            DownloadsScreen()
                .tabItem { Label(L10n.tr("downloads"), systemImage: "arrow.down.circle") }
                .tag(Tab.downloads)
            SettingsScreen()
                .tabItem { Label(L10n.tr("settings"), systemImage: "gearshape") }
                .tag(Tab.settings)
        }
        .sheet(item: $router.activeSheet) { sheet in
            SheetDestination(sheet: sheet)
        }
        .toast()
    }
}

struct SheetDestination: View {
    let sheet: AppSheet
    @Environment(AppModel.self) private var model

    var body: some View {
        switch sheet {
        case .songActions(let song):
            SongActionsSheet(song: song, model: model)
                .presentationDetents([.medium, .large])
        default:
            Text("placeholder")
        }
    }
}
