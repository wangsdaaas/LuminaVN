import SwiftUI

@main
struct LuminaVNApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var store = GameLibraryStore()
    @State private var activeGame: VNGame?

    var body: some Scene {
        WindowGroup {
            MainTabView(store: store, activeGame: $activeGame)
                .preferredColorScheme(.dark)
                .fullScreenCover(item: $activeGame) { game in
                    VNPlayerContainerView(game: game, store: store) {
                        activeGame = nil
                    }
                }
                .onOpenURL { url in
                    store.importFromURL(url)
                }
        }
    }
}

struct MainTabView: View {
    @ObservedObject var store: GameLibraryStore
    @Binding var activeGame: VNGame?
    @State private var selectedTab: Int = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            LibraryView(store: store, onLaunchGame: { game in
                activeGame = game
            })
            .tabItem {
                Label("游戏库", systemImage: "books.vertical.fill")
            }
            .tag(0)

            SettingsView(store: store)
                .tabItem {
                    Label("设置", systemImage: "slider.horizontal.3")
                }
                .tag(1)
        }
        .tint(LuminaTheme.accent)
    }
}
