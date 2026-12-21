import Foundation
import Combine

@MainActor
final class SettingsStore: ObservableObject {
    @Published var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            DiskStore.save(settings, to: "settings.json")
        }
    }

    init() {
        settings = DiskStore.load(AppSettings.self, from: "settings.json") ?? AppSettings()
    }

    func reset() {
        settings = AppSettings()
    }
}
