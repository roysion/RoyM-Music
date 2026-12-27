import Foundation

/// The six built-in platforms supported by LX Music custom-source scripts.
enum LXPlatform: String, Codable, CaseIterable, Hashable, Sendable {
    case kw
    case kg
    case tx
    case wy
    case mg
    case qs

    var title: String {
        switch self {
        case .kw: return String(localized: "酷我音乐")
        case .kg: return String(localized: "酷狗音乐")
        case .tx: return String(localized: "QQ音乐")
        case .wy: return String(localized: "网易云音乐")
        case .mg: return String(localized: "咪咕音乐")
        case .qs: return String(localized: "汽水音乐")
        }
    }

    var shortTitle: String {
        switch self {
        case .kw: return String(localized: "酷我")
        case .kg: return String(localized: "酷狗")
        case .tx: return "QQ"
        case .wy: return String(localized: "网易")
        case .mg: return String(localized: "咪咕")
        case .qs: return String(localized: "汽水")
        }
    }

    var sourceID: String { "lx-\(rawValue)" }

    var symbolName: String {
        switch self {
        case .kw: return "waveform"
        case .kg: return "music.note"
        case .tx: return "music.note.list"
        case .wy: return "music.quarternote.3"
        case .mg: return "dot.radiowaves.left.and.right"
        case .qs: return "bubbles.and.sparkles"
        }
    }

    static func fromSourceID(_ sourceID: String) -> LXPlatform? {
        guard sourceID.hasPrefix("lx-") else { return nil }
        return LXPlatform(rawValue: String(sourceID.dropFirst(3)))
    }
}

struct LXDeclaredSource: Codable, Hashable, Sendable {
    var platform: LXPlatform
    var name: String?
    var actions: [String]
    var qualities: [AudioQuality]

    var supportsMusicURL: Bool {
        actions.contains("musicUrl") && !qualities.isEmpty
    }
}

struct LXScriptMetadata: Codable, Hashable, Sendable {
    var name: String
    var description: String = ""
    var version: String = "1.0.0"
    var author: String = ""
    var homepage: String = ""
}

struct LXScriptRecord: Codable, Identifiable, Hashable, Sendable {
    var id: UUID = UUID()
    var metadata: LXScriptMetadata
    var rawScript: String
    var enabled: Bool = true
    var addedAt: Date = Date()
    var sourceURL: String?
}

/// The data a built-in platform search keeps so a custom source can resolve a stream.
struct LXTrackPayload: Codable, Hashable, Sendable {
    var platform: LXPlatform
    var songID: String
    /// The complete musicInfo object serialized as JSON, matching LX Music's host shape.
    var musicInfoJSON: String
}
