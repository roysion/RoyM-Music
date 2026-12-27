import Foundation

/// The four audio qualities used by the source configuration format.
enum AudioQuality: String, Codable, CaseIterable, Identifiable, Hashable, Comparable, Sendable {
    case standard = "128k"
    case high = "320k"
    case lossless = "flac"
    case hiRes = "flac24bit"

    var id: String { rawValue }

    var rank: Int {
        switch self {
        case .standard: return 0
        case .high: return 1
        case .lossless: return 2
        case .hiRes: return 3
        }
    }

    var title: String {
        switch self {
        case .standard: return String(localized: "标准音质")
        case .high: return String(localized: "高品质")
        case .lossless: return String(localized: "无损音质")
        case .hiRes: return String(localized: "Hi-Res 无损")
        }
    }

    var shortLabel: String {
        switch self {
        case .standard: return "128K"
        case .high: return "320K"
        case .lossless: return "FLAC"
        case .hiRes: return "HI-RES"
        }
    }

    var detail: String {
        switch self {
        case .standard: return String(localized: "省流量，适合移动网络")
        case .high: return String(localized: "细节与体积的平衡")
        case .lossless: return String(localized: "CD 级无损压缩")
        case .hiRes: return String(localized: "超越 CD 的高解析度")
        }
    }

    static func < (lhs: AudioQuality, rhs: AudioQuality) -> Bool {
        lhs.rank < rhs.rank
    }
}

enum TrackKind: String, Codable, Hashable, Sendable {
    case demo
    case remote
    case local
    case downloaded
}

/// One source's handle for a song. A `Track` can carry several candidates so the
/// resolver can fall back to another source when a stream fails.
struct TrackCandidate: Identifiable, Codable, Hashable, Sendable {
    var sourceID: String
    var remoteID: String
    var title: String
    var artist: String
    var album: String
    var duration: TimeInterval?
    var coverURL: String?
    var qualities: [AudioQuality]
    /// Set when this candidate comes from a built-in LX platform search.
    var lx: LXTrackPayload? = nil
    /// Set when this candidate comes from an imported MusicFree plugin.
    var musicFree: MusicFreeTrackPayload? = nil

    var id: String { "\(sourceID)::\(remoteID)" }
}

struct Track: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var title: String
    var artist: String
    var album: String = ""
    var duration: TimeInterval?
    var coverURL: String?
    var coverAssetName: String?
    /// File name of a cover image stored alongside a downloaded track.
    var localCoverFile: String? = nil
    var kind: TrackKind
    var sourceID: String?
    var remoteID: String?
    /// Bundle resource stem for demo tracks, or a file name for local/downloaded tracks.
    var resource: String?
    var qualities: [AudioQuality] = []
    /// Other sources that can also serve this song.
    var alternates: [TrackCandidate] = []
    /// LX payload for a primary candidate belonging to a custom-source platform.
    var lx: LXTrackPayload? = nil
    /// MusicFree payload for a primary candidate belonging to an imported plugin.
    var musicFree: MusicFreeTrackPayload? = nil

    var identityKey: String {
        Track.identityKey(title: title, artist: artist)
    }

    var coverImageURL: URL? {
        if let url = Track.resolvedCoverURL(from: coverURL) {
            return url
        }
        for candidate in alternates {
            if let url = Track.resolvedCoverURL(from: candidate.coverURL) {
                return url
            }
        }
        return nil
    }

    var displayAlbum: String {
        album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? String(localized: "未知专辑")
            : album
    }

    var primaryCandidate: TrackCandidate? {
        guard kind == .remote, let sourceID, let remoteID else { return nil }
        return TrackCandidate(
            sourceID: sourceID,
            remoteID: remoteID,
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            coverURL: coverURL,
            qualities: qualities,
            lx: lx,
            musicFree: musicFree
        )
    }

    var allCandidates: [TrackCandidate] {
        guard var primary = primaryCandidate else { return [] }
        // Prefer the richest quality list we have for the primary candidate.
        if primary.qualities.isEmpty { primary.qualities = qualities }
        var seen: Set<String> = [primary.id]
        var result = [primary]
        for alternate in alternates where seen.insert(alternate.id).inserted {
            result.append(alternate)
        }
        return result
    }

    static func identityKey(title: String, artist: String) -> String {
        "\(title.lxFolded)|\(artist.lxFolded)"
    }

    static func from(candidate: TrackCandidate) -> Track {
        Track(
            id: "remote::\(candidate.sourceID)::\(candidate.remoteID)",
            title: candidate.title,
            artist: candidate.artist,
            album: candidate.album,
            duration: candidate.duration,
            coverURL: candidate.coverURL,
            coverAssetName: nil,
            kind: .remote,
            sourceID: candidate.sourceID,
            remoteID: candidate.remoteID,
            resource: nil,
            qualities: candidate.qualities,
            alternates: [],
            lx: candidate.lx,
            musicFree: candidate.musicFree
        )
    }

    mutating func merge(candidate: TrackCandidate) {
        if candidate.id == primaryCandidate?.id {
            if candidate.qualities.count > qualities.count { qualities = candidate.qualities }
            if (coverURL ?? "").isEmpty, let url = candidate.coverURL { coverURL = url }
            if duration == nil { duration = candidate.duration }
            if lx == nil, let payload = candidate.lx { lx = payload }
            if musicFree == nil, let payload = candidate.musicFree { musicFree = payload }
            return
        }
        guard !alternates.contains(where: { $0.id == candidate.id }) else { return }
        if (coverURL ?? "").isEmpty,
           let url = candidate.coverURL,
           !url.isEmpty {
            coverURL = url
        }
        alternates.append(candidate)
    }

    private static func resolvedCoverURL(from raw: String?) -> URL? {
        guard var raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        if raw.hasPrefix("//") { raw = "https:" + raw }
        return URL(string: raw)
    }
}
