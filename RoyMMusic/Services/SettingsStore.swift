import Foundation
import Combine

/// Localization helpers shared by the app.
///
/// SwiftUI automatically localizes string literals passed to `Text`, `Label`,
/// etc. Some labels are passed around as `String` values instead (model
/// titles, reusable helper components). Those go through the runtime lookup
/// below so that the Simplified Chinese source key can still resolve from
/// `Localizable.xcstrings`.
enum AppLocalization {
    static let appleLanguagesKey = "AppleLanguages"

    /// Localizes a runtime string whose value is the Simplified Chinese
    /// source key. Unknown keys are returned unchanged.
    static func string(_ value: String) -> String {
        String(localized: String.LocalizationValue(value))
    }

    /// Writes (or removes) the per-app `AppleLanguages` override. The override
    /// only takes effect after the app is relaunched, which is why the settings
    /// UI shows a restart alert after changing the language.
    static func applyLanguageOverride(
        _ language: AppLanguage,
        defaults: UserDefaults = .standard
    ) {
        if let code = language.languageCode {
            defaults.set([code], forKey: appleLanguagesKey)
        } else {
            defaults.removeObject(forKey: appleLanguagesKey)
        }
    }
}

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

    /// Applies an in-app language choice. The override is only read by the
    /// system at launch, so callers present a restart prompt afterwards.
    ///
    /// Deliberately does not touch `AppleLanguages` during startup: UI tests
    /// pass `-AppleLanguages (zh-Hans)` as a launch argument, and the argument
    /// domain must keep precedence over any persisted app-domain value.
    func setLanguage(_ language: AppLanguage) {
        settings.language = language
        AppLocalization.applyLanguageOverride(language)
    }

    func reset() {
        settings = AppSettings()
        AppLocalization.applyLanguageOverride(.system)
    }
}
