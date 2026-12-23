import Foundation

enum AppearanceMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return String(localized: "跟随系统")
        case .light: return String(localized: "浅色")
        case .dark: return String(localized: "深色")
        }
    }
}

enum AccentTheme: String, Codable, CaseIterable, Identifiable, Sendable {
    case aurora
    case sunset
    case violet
    case ocean
    case mint
    case gold

    var id: String { rawValue }

    var title: String {
        switch self {
        case .aurora: return String(localized: "极光")
        case .sunset: return String(localized: "落日")
        case .violet: return String(localized: "暮紫")
        case .ocean: return String(localized: "深海")
        case .mint: return String(localized: "薄荷")
        case .gold: return String(localized: "琥珀")
        }
    }

    var startHex: String {
        switch self {
        case .aurora: return "#FF6B8B"
        case .sunset: return "#FF9A5A"
        case .violet: return "#B18CFF"
        case .ocean: return "#4CC9F0"
        case .mint: return "#34D399"
        case .gold: return "#FBD34D"
        }
    }

    var endHex: String {
        switch self {
        case .aurora: return "#8B5CF6"
        case .sunset: return "#FF4D6D"
        case .violet: return "#6D4AE8"
        case .ocean: return "#2F6BFF"
        case .mint: return "#0EA5A4"
        case .gold: return "#F97316"
        }
    }
}

enum AppLanguage: String, Codable, CaseIterable, Identifiable, Sendable {
    case system
    case simplifiedChinese
    case traditionalChinese
    case english

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return String(localized: "跟随系统")
        case .simplifiedChinese: return String(localized: "简体中文")
        case .traditionalChinese: return String(localized: "繁體中文")
        case .english: return "English"
        }
    }

    /// Value written to the process' AppleLanguages override. `nil` means the
    /// system preference should win.
    var languageCode: String? {
        switch self {
        case .system: return nil
        case .simplifiedChinese: return "zh-Hans"
        case .traditionalChinese: return "zh-Hant"
        case .english: return "en"
        }
    }
}

enum AudioEffectPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case off
    case standard
    case pop
    case rock
    case vocal
    case bass
    case live
    case surround
    /// Custom workbench mode. Uses the values stored in
    /// `AppSettings.audioWorkbenchValues` instead of a fixed tone template.
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return String(localized: "AudioEffectPreset.off")
        case .standard: return String(localized: "标准")
        case .pop: return String(localized: "流行")
        case .rock: return String(localized: "摇滚")
        case .vocal: return String(localized: "人声")
        case .bass: return String(localized: "重低音")
        case .live: return String(localized: "现场")
        case .surround: return String(localized: "3D 环绕")
        case .custom: return String(localized: "自定义")
        }
    }
}

struct AppSettings: Codable, Equatable, Sendable {
    var preferredQuality: AudioQuality = .high
    var language: AppLanguage = .system
    var appearance: AppearanceMode = .system
    var accent: AccentTheme = .aurora
    var showTranslation: Bool = true
    var showTranslationInPreview: Bool = true
    var coverLyricsLineCount: Int = 2
    var lyricsOffset: Double = 0
    var searchLimit: Int = 20
    var useOnlineLyrics: Bool = true
    var audioEffect: AudioEffectPreset = .off
    var audioEffectIntensity: Double = 1.0
    /// Live custom workbench values (5-band EQ, preamp, reverb, surround).
    /// Used by the engine when `audioEffect == .custom`.
    var audioWorkbenchValues: AudioWorkbenchValues = .flat
    /// Saved workbench profiles keyed by `AudioOutputProfileKey.rawValue`.
    var audioWorkbenchProfiles: [String: AudioWorkbenchValues] = [:]
    /// Output-device slot currently selected in the workbench UI.
    var audioWorkbenchActiveProfile: AudioOutputProfileKey = .other
    /// Persisted A/B bypass: auditions the unprocessed signal while still
    /// running loudness normalization and the output limiter.
    var audioWorkbenchBypassed: Bool = false
    /// User-named custom workbench presets.
    var audioEffectCustomPresets: [AudioCustomPreset] = []
    var normalizationEnabled: Bool = false
    var crossfadeEnabled: Bool = false
    var crossfadeSeconds: Double = 4
    var lockscreenLyricsEnabled: Bool = true
    /// Player gesture switches (edge swipe back, vertical track swipes and
    /// swipe-down to dismiss).
    var playerEdgeSwipeBackEnabled: Bool = true
    var playerVerticalSwipeEnabled: Bool = true
    var playerSwipeDownToDismissEnabled: Bool = true
    /// Background downloads, Wi-Fi-only policy and completion notifications.
    var backgroundDownloadsEnabled: Bool = true
    var downloadsWiFiOnly: Bool = false
    /// Pause new downloads while the device is in Low Power Mode.
    var downloadsPauseInLowPowerMode: Bool = true
    var downloadNotificationsEnabled: Bool = true
    /// First-run onboarding (shown once; reset-all-data can show it again).
    var onboardingCompleted: Bool = false

    init() {}

    private enum CodingKeys: String, CodingKey {
        case preferredQuality
        case language
        case appearance
        case accent
        case showTranslation
        case showTranslationInPreview
        case coverLyricsLineCount
        case lyricsOffset
        case searchLimit
        case useOnlineLyrics
        case audioEffect
        case audioEffectIntensity
        case audioWorkbenchValues
        case audioWorkbenchProfiles
        case audioWorkbenchActiveProfile
        case audioWorkbenchBypassed
        case audioEffectCustomPresets
        case normalizationEnabled
        case crossfadeEnabled
        case crossfadeSeconds
        case lockscreenLyricsEnabled
        case playerEdgeSwipeBackEnabled
        case playerVerticalSwipeEnabled
        case playerSwipeDownToDismissEnabled
        case backgroundDownloadsEnabled
        case downloadsWiFiOnly
        case downloadsPauseInLowPowerMode
        case downloadNotificationsEnabled
        case onboardingCompleted
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        preferredQuality = try container.decodeIfPresent(AudioQuality.self, forKey: .preferredQuality) ?? .high
        language = try container.decodeIfPresent(AppLanguage.self, forKey: .language) ?? .system
        appearance = try container.decodeIfPresent(AppearanceMode.self, forKey: .appearance) ?? .system
        accent = try container.decodeIfPresent(AccentTheme.self, forKey: .accent) ?? .aurora
        showTranslation = try container.decodeIfPresent(Bool.self, forKey: .showTranslation) ?? true
        showTranslationInPreview = try container.decodeIfPresent(Bool.self, forKey: .showTranslationInPreview) ?? true
        coverLyricsLineCount = try container.decodeIfPresent(Int.self, forKey: .coverLyricsLineCount) ?? 2
        lyricsOffset = try container.decodeIfPresent(Double.self, forKey: .lyricsOffset) ?? 0
        searchLimit = try container.decodeIfPresent(Int.self, forKey: .searchLimit) ?? 20
        useOnlineLyrics = try container.decodeIfPresent(Bool.self, forKey: .useOnlineLyrics) ?? true
        audioEffect = try container.decodeIfPresent(AudioEffectPreset.self, forKey: .audioEffect) ?? .off
        audioEffectIntensity = try container.decodeIfPresent(Double.self, forKey: .audioEffectIntensity) ?? 1.0
        // Newer workbench fields are decoded tolerantly so settings written by
        // older builds, or a partially corrupt entry, still migrate cleanly.
        audioWorkbenchValues = (try? container.decodeIfPresent(
            AudioWorkbenchValues.self,
            forKey: .audioWorkbenchValues
        )) ?? .flat
        audioWorkbenchProfiles = (try? container.decodeIfPresent(
            [String: AudioWorkbenchValues].self,
            forKey: .audioWorkbenchProfiles
        )) ?? [:]
        audioWorkbenchActiveProfile = (try? container.decodeIfPresent(
            AudioOutputProfileKey.self,
            forKey: .audioWorkbenchActiveProfile
        )) ?? .other
        audioWorkbenchBypassed = (try? container.decodeIfPresent(
            Bool.self,
            forKey: .audioWorkbenchBypassed
        )) ?? false
        audioEffectCustomPresets = (try? container.decodeIfPresent(
            [AudioCustomPreset].self,
            forKey: .audioEffectCustomPresets
        )) ?? []
        normalizationEnabled = try container.decodeIfPresent(Bool.self, forKey: .normalizationEnabled) ?? false
        crossfadeEnabled = try container.decodeIfPresent(Bool.self, forKey: .crossfadeEnabled) ?? false
        crossfadeSeconds = try container.decodeIfPresent(Double.self, forKey: .crossfadeSeconds) ?? 4
        lockscreenLyricsEnabled = try container.decodeIfPresent(Bool.self, forKey: .lockscreenLyricsEnabled) ?? true
        playerEdgeSwipeBackEnabled = try container.decodeIfPresent(
            Bool.self,
            forKey: .playerEdgeSwipeBackEnabled
        ) ?? true
        playerVerticalSwipeEnabled = try container.decodeIfPresent(
            Bool.self,
            forKey: .playerVerticalSwipeEnabled
        ) ?? true
        playerSwipeDownToDismissEnabled = try container.decodeIfPresent(
            Bool.self,
            forKey: .playerSwipeDownToDismissEnabled
        ) ?? true
        backgroundDownloadsEnabled = try container.decodeIfPresent(
            Bool.self,
            forKey: .backgroundDownloadsEnabled
        ) ?? true
        downloadsWiFiOnly = try container.decodeIfPresent(
            Bool.self,
            forKey: .downloadsWiFiOnly
        ) ?? false
        downloadsPauseInLowPowerMode = try container.decodeIfPresent(
            Bool.self,
            forKey: .downloadsPauseInLowPowerMode
        ) ?? true
        downloadNotificationsEnabled = try container.decodeIfPresent(
            Bool.self,
            forKey: .downloadNotificationsEnabled
        ) ?? true
        // A legacy settings file predates onboarding; do not surprise
        // upgrading users with the first-run flow. New installs use
        // AppSettings() (false) when no settings file exists.
        onboardingCompleted = try container.decodeIfPresent(
            Bool.self,
            forKey: .onboardingCompleted
        ) ?? true
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(preferredQuality, forKey: .preferredQuality)
        try container.encode(language, forKey: .language)
        try container.encode(appearance, forKey: .appearance)
        try container.encode(accent, forKey: .accent)
        try container.encode(showTranslation, forKey: .showTranslation)
        try container.encode(showTranslationInPreview, forKey: .showTranslationInPreview)
        try container.encode(coverLyricsLineCount, forKey: .coverLyricsLineCount)
        try container.encode(lyricsOffset, forKey: .lyricsOffset)
        try container.encode(searchLimit, forKey: .searchLimit)
        try container.encode(useOnlineLyrics, forKey: .useOnlineLyrics)
        try container.encode(audioEffect, forKey: .audioEffect)
        try container.encode(audioEffectIntensity, forKey: .audioEffectIntensity)
        try container.encode(audioWorkbenchValues, forKey: .audioWorkbenchValues)
        try container.encode(audioWorkbenchProfiles, forKey: .audioWorkbenchProfiles)
        try container.encode(audioWorkbenchActiveProfile, forKey: .audioWorkbenchActiveProfile)
        try container.encode(audioWorkbenchBypassed, forKey: .audioWorkbenchBypassed)
        try container.encode(audioEffectCustomPresets, forKey: .audioEffectCustomPresets)
        try container.encode(normalizationEnabled, forKey: .normalizationEnabled)
        try container.encode(crossfadeEnabled, forKey: .crossfadeEnabled)
        try container.encode(crossfadeSeconds, forKey: .crossfadeSeconds)
        try container.encode(lockscreenLyricsEnabled, forKey: .lockscreenLyricsEnabled)
        try container.encode(playerEdgeSwipeBackEnabled, forKey: .playerEdgeSwipeBackEnabled)
        try container.encode(playerVerticalSwipeEnabled, forKey: .playerVerticalSwipeEnabled)
        try container.encode(playerSwipeDownToDismissEnabled, forKey: .playerSwipeDownToDismissEnabled)
        try container.encode(backgroundDownloadsEnabled, forKey: .backgroundDownloadsEnabled)
        try container.encode(downloadsWiFiOnly, forKey: .downloadsWiFiOnly)
        try container.encode(downloadsPauseInLowPowerMode, forKey: .downloadsPauseInLowPowerMode)
        try container.encode(downloadNotificationsEnabled, forKey: .downloadNotificationsEnabled)
        try container.encode(onboardingCompleted, forKey: .onboardingCompleted)
    }
}
