import SwiftUI

@main struct YingDaiApp: App {
    @StateObject private var store = LibraryStore()
    @Environment(\.scenePhase) private var scenePhase
    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
                .onAppear { store.importShares() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { store.importShares() }
                }
        }
    }
}
