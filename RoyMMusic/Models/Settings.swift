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

struct AppSettings: Codable, Equatable, Sendable {
    var preferredQuality: AudioQuality = .high
    var appearance: AppearanceMode = .system
    var accent: AccentTheme = .aurora
    var showTranslation: Bool = true
    var searchLimit: Int = 20
    var useOnlineLyrics: Bool = true

    init() {}

    private enum CodingKeys: String, CodingKey {
        case preferredQuality
        case appearance
        case accent
        case showTranslation
        case searchLimit
        case useOnlineLyrics
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        preferredQuality = try container.decodeIfPresent(AudioQuality.self, forKey: .preferredQuality) ?? .high
        appearance = try container.decodeIfPresent(AppearanceMode.self, forKey: .appearance) ?? .system
        accent = try container.decodeIfPresent(AccentTheme.self, forKey: .accent) ?? .aurora
        showTranslation = try container.decodeIfPresent(Bool.self, forKey: .showTranslation) ?? true
        searchLimit = try container.decodeIfPresent(Int.self, forKey: .searchLimit) ?? 20
        useOnlineLyrics = try container.decodeIfPresent(Bool.self, forKey: .useOnlineLyrics) ?? true
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(preferredQuality, forKey: .preferredQuality)
        try container.encode(appearance, forKey: .appearance)
        try container.encode(accent, forKey: .accent)
        try container.encode(showTranslation, forKey: .showTranslation)
        try container.encode(searchLimit, forKey: .searchLimit)
        try container.encode(useOnlineLyrics, forKey: .useOnlineLyrics)
    }
}
