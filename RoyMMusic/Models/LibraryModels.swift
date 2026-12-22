import Foundation

struct Playlist: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var name: String
    var note: String
    var createdAt: Date
    var updatedAt: Date
    var tracks: [Track]

    init(
        id: String = UUID().uuidString,
        name: String,
        note: String = "",
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        tracks: [Track] = []
    ) {
        self.id = id
        self.name = name
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.tracks = tracks
    }
}

struct DownloadedTrack: Identifiable, Codable, Hashable, Sendable {
    var track: Track
    var fileName: String
    var quality: AudioQuality?
    var downloadedAt: Date
    var fileSize: Int64

    var id: String { track.identityKey }
}

/// A single timed word (or segment) inside a lyric line. Timings are absolute
/// seconds from the start of the audio. `end` is optional because enhanced LRC
/// word tags only carry a start time; renderers derive the end from the next
/// word or the next line when it is missing.
struct LyricWord: Hashable, Sendable {
    let start: TimeInterval
    var end: TimeInterval?
    let text: String

    init(start: TimeInterval, end: TimeInterval? = nil, text: String) {
        self.start = start
        self.end = end
        self.text = text
    }
}

struct LyricsLine: Identifiable, Hashable, Sendable {
    let id: Int
    let time: TimeInterval
    let text: String
    var translation: String?
    /// Optional word-level timings. `nil` means the line only has line-level
    /// timing (or is unsynced); the existing line rendering is used in that case.
    var words: [LyricWord]?

    init(
        id: Int,
        time: TimeInterval,
        text: String,
        translation: String? = nil,
        words: [LyricWord]? = nil
    ) {
        self.id = id
        self.time = time
        self.text = text
        self.translation = translation
        self.words = words
    }

    var hasWordTiming: Bool {
        guard let words else { return false }
        return words.contains { word in
            word.start.isFinite
                && !word.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}

struct ParsedLyrics: Equatable, Sendable {
    let lines: [LyricsLine]
    let isSynced: Bool

    var isEmpty: Bool { lines.isEmpty }

    /// True when at least one line carries usable word-level timings.
    var hasWordTiming: Bool { lines.contains { $0.hasWordTiming } }

    static let empty = ParsedLyrics(lines: [], isSynced: false)
}
