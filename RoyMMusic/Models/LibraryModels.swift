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

struct LyricsLine: Identifiable, Hashable, Sendable {
    let id: Int
    let time: TimeInterval
    let text: String
    var translation: String?
}

struct ParsedLyrics: Equatable, Sendable {
    let lines: [LyricsLine]
    let isSynced: Bool

    var isEmpty: Bool { lines.isEmpty }

    static let empty = ParsedLyrics(lines: [], isSynced: false)
}
