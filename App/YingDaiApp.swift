import SwiftUI

@main @MainActor struct YingDaiApp: App {
    @StateObject private var store = LibraryStore.shared
    @AppStorage("appearance") private var appearance = "system"
    @Environment(\.scenePhase) private var scenePhase

    private var colorScheme: ColorScheme? {
        switch appearance {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }
    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme(colorScheme)
                .onAppear { store.importShares() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { store.importShares() }
                }
        }
    }
}
