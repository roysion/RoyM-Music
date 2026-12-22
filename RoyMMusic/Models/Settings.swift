import Foundation

enum AppearanceMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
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
        case .aurora: return "极光"
        case .sunset: return "落日"
        case .violet: return "暮紫"
        case .ocean: return "深海"
        case .mint: return "薄荷"
        case .gold: return "琥珀"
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

enum AudioEffectPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case off
    case standard
    case pop
    case rock
    case vocal
    case bass
    case live
    case surround

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return "关闭"
        case .standard: return "标准"
        case .pop: return "流行"
        case .rock: return "摇滚"
        case .vocal: return "人声"
        case .bass: return "重低音"
        case .live: return "现场"
        case .surround: return "3D 环绕"
        }
    }
}

struct AppSettings: Codable, Equatable, Sendable {
    var preferredQuality: AudioQuality = .high
    var appearance: AppearanceMode = .system
    var accent: AccentTheme = .aurora
    var showTranslation: Bool = true
    var searchLimit: Int = 20
    var useOnlineLyrics: Bool = true
    var audioEffect: AudioEffectPreset = .off
    var audioEffectIntensity: Double = 1.0
    var normalizationEnabled: Bool = false
    var crossfadeEnabled: Bool = false
    var crossfadeSeconds: Double = 4
    var visualizerEnabled: Bool = true
    var lockscreenLyricsEnabled: Bool = true

    init() {}

    private enum CodingKeys: String, CodingKey {
        case preferredQuality
        case appearance
        case accent
        case showTranslation
        case searchLimit
        case useOnlineLyrics
        case audioEffect
        case audioEffectIntensity
        case normalizationEnabled
        case crossfadeEnabled
        case crossfadeSeconds
        case visualizerEnabled
        case lockscreenLyricsEnabled
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        preferredQuality = try container.decodeIfPresent(AudioQuality.self, forKey: .preferredQuality) ?? .high
        appearance = try container.decodeIfPresent(AppearanceMode.self, forKey: .appearance) ?? .system
        accent = try container.decodeIfPresent(AccentTheme.self, forKey: .accent) ?? .aurora
        showTranslation = try container.decodeIfPresent(Bool.self, forKey: .showTranslation) ?? true
        searchLimit = try container.decodeIfPresent(Int.self, forKey: .searchLimit) ?? 20
        useOnlineLyrics = try container.decodeIfPresent(Bool.self, forKey: .useOnlineLyrics) ?? true
        audioEffect = try container.decodeIfPresent(AudioEffectPreset.self, forKey: .audioEffect) ?? .off
        audioEffectIntensity = try container.decodeIfPresent(Double.self, forKey: .audioEffectIntensity) ?? 1.0
        normalizationEnabled = try container.decodeIfPresent(Bool.self, forKey: .normalizationEnabled) ?? false
        crossfadeEnabled = try container.decodeIfPresent(Bool.self, forKey: .crossfadeEnabled) ?? false
        crossfadeSeconds = try container.decodeIfPresent(Double.self, forKey: .crossfadeSeconds) ?? 4
        visualizerEnabled = try container.decodeIfPresent(Bool.self, forKey: .visualizerEnabled) ?? true
        lockscreenLyricsEnabled = try container.decodeIfPresent(Bool.self, forKey: .lockscreenLyricsEnabled) ?? true
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(preferredQuality, forKey: .preferredQuality)
        try container.encode(appearance, forKey: .appearance)
        try container.encode(accent, forKey: .accent)
        try container.encode(showTranslation, forKey: .showTranslation)
        try container.encode(searchLimit, forKey: .searchLimit)
        try container.encode(useOnlineLyrics, forKey: .useOnlineLyrics)
        try container.encode(audioEffect, forKey: .audioEffect)
        try container.encode(audioEffectIntensity, forKey: .audioEffectIntensity)
        try container.encode(normalizationEnabled, forKey: .normalizationEnabled)
        try container.encode(crossfadeEnabled, forKey: .crossfadeEnabled)
        try container.encode(crossfadeSeconds, forKey: .crossfadeSeconds)
        try container.encode(visualizerEnabled, forKey: .visualizerEnabled)
        try container.encode(lockscreenLyricsEnabled, forKey: .lockscreenLyricsEnabled)
    }
}
