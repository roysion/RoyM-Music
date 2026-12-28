import SwiftUI
import UIKit

/// Receives the completion handler for background download session events.
/// The download coordinator picks the handler up from the shared bridge and
/// calls it after all persisted transfers/files have been processed.
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        guard identifier == DownloadSessionConfig.backgroundIdentifier else {
            completionHandler()
            return
        }
        BackgroundDownloadEventBridge.shared.storeCompletionHandler(completionHandler)
    }
}

@main
@MainActor
struct RoyMMusicApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var app = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .environmentObject(app.settings)
                .environmentObject(app.registry)
                .environmentObject(app.lxSources)
                .environmentObject(app.musicFreeSources)
                .environmentObject(app.homeFeed)
                .environmentObject(app.library)
                .environmentObject(app.downloads)
                .environmentObject(app.player)
                .environmentObject(app.player.clock)
                .environmentObject(app.search)
                .environmentObject(app.lyrics)
                .environmentObject(app.updates)
                .environmentObject(app.sourceHealth)
        }
    }
}
