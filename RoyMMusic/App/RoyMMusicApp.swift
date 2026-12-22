import SwiftUI

@main
@MainActor
struct RoyMMusicApp: App {
    @StateObject private var app = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .environmentObject(app.settings)
                .environmentObject(app.registry)
                .environmentObject(app.lxSources)
                .environmentObject(app.homeFeed)
                .environmentObject(app.library)
                .environmentObject(app.downloads)
                .environmentObject(app.player)
                .environmentObject(app.player.clock)
                .environmentObject(app.player.visualizer)
                .environmentObject(app.search)
                .environmentObject(app.lyrics)
                .environmentObject(app.updates)
        }
    }
}
