import Foundation
import Combine

enum RepeatMode: String, CaseIterable, Codable, Sendable {
    case off
    case all
    case one

    var iconName: String {
        switch self {
        case .off, .all: return "repeat"
        case .one: return "repeat.1"
        }
    }

    var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }
}

/// Compact state of a lookahead item, published so the queue UI can show what
/// is already prepared.
enum PlaybackCacheState: String, Equatable, Sendable {
    case preparing
    case ready
    case failed
}

/// A source the user can choose for a song, together with the metadata the
/// Now Playing menus need. `recentLatencyMs` is the last successful resolve
/// latency recorded for this song on the same source, when available.
struct PlaybackSourceOption: Identifiable, Equatable, Sendable {
    let id: String
    /// The candidate to pass to `switchCurrentSource(to:)`.
    let candidate: TrackCandidate
    let sourceID: String
    let sourceName: String
    let qualities: [AudioQuality]
    let isCurrent: Bool
    let isSaved: Bool
    let recentLatencyMs: Int?
}

/// User choice for a single song. A nil source or quality field means
/// "automatic" for that dimension.
struct SongPlaybackPreference: Codable, Equatable, Sendable {
    var sourceID: String? = nil
    var candidateID: String? = nil
    var sourceName: String? = nil
    var quality: AudioQuality? = nil
    var updatedAt: Date

    var isAutomatic: Bool { sourceID == nil && quality == nil }
}

/// Latest successful resolution for a song, kept only as diagnostics for the
/// source menu (for example "最近解析 320ms").
struct PlaybackResolutionStats: Codable, Equatable, Sendable {
    var sourceName: String
    var quality: AudioQuality?
    var latencyMs: Int
    var recordedAt: Date
}

private struct PlaybackPreferenceSnapshot: Codable {
    var version: Int = 1
    var preferences: [String: SongPlaybackPreference] = [:]
    var resolutionStats: [String: PlaybackResolutionStats] = [:]
}

/// Persisted per-song source/quality choices keyed by `Track.identityKey`.
/// The store is intentionally independent from the global quality setting:
/// a saved per-song choice wins, otherwise playback keeps the automatic
/// behavior driven by `AppSettings.preferredQuality`.
@MainActor
final class PlaybackPreferenceStore: ObservableObject {
    @Published private(set) var preferences: [String: SongPlaybackPreference] = [:]
    @Published private(set) var resolutionStats: [String: PlaybackResolutionStats] = [:]

    static let fileName = "playback-preferences.json"

    init() {
        guard let snapshot = DiskStore.load(PlaybackPreferenceSnapshot.self, from: Self.fileName) else { return }
        preferences = snapshot.preferences
        resolutionStats = snapshot.resolutionStats
    }

    func preference(for identityKey: String) -> SongPlaybackPreference? {
        preferences[identityKey]
    }

    func quality(for identityKey: String) -> AudioQuality? {
        preferences[identityKey]?.quality
    }

    func stats(for identityKey: String) -> PlaybackResolutionStats? {
        resolutionStats[identityKey]
    }

    /// The candidate matching the saved source choice, preferring the exact
    /// candidate that was chosen and falling back to its source ID.
    func matchingCandidate(
        for track: Track,
        preference: SongPlaybackPreference? = nil
    ) -> TrackCandidate? {
        guard let pref = preference ?? preferences[track.identityKey],
              let sourceID = pref.sourceID else { return nil }
        let candidates = track.allCandidates
        if let candidateID = pref.candidateID,
           let exact = candidates.first(where: { $0.id == candidateID }) {
            return exact
        }
        return candidates.first(where: { $0.sourceID == sourceID })
    }

    /// Returns `track` with the saved source candidate promoted to primary,
    /// preserving every candidate as an alternate so fallback still works.
    func applyingSourcePreference(to track: Track) -> Track {
        guard track.kind == .remote,
              let pref = preference(for: track.identityKey),
              let candidate = matchingCandidate(for: track, preference: pref),
              candidate.id != track.primaryCandidate?.id else { return track }
        // Promote the saved candidate in place so the song's identity
        // (title/artist/album/id) and queue position stay stable even when the
        // candidate came from a fuzzy source search.
        var updated = track
        updated.id = "remote::\(candidate.sourceID)::\(candidate.remoteID)"
        updated.sourceID = candidate.sourceID
        updated.remoteID = candidate.remoteID
        updated.qualities = Array(Set(track.qualities).union(candidate.qualities)).sorted(by: >)
        updated.lx = candidate.lx
        updated.musicFree = candidate.musicFree
        updated.alternates = track.allCandidates.filter { $0.id != candidate.id }
        if updated.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !candidate.album.isEmpty {
            updated.album = candidate.album
        }
        if (updated.coverURL ?? "").isEmpty,
           let cover = candidate.coverURL,
           !cover.isEmpty {
            updated.coverURL = cover
        }
        if updated.duration == nil {
            updated.duration = candidate.duration
        }
        return updated
    }

    func setSource(identityKey: String, candidate: TrackCandidate, sourceName: String?) {
        var pref = preferences[identityKey] ?? SongPlaybackPreference(updatedAt: Date())
        pref.sourceID = candidate.sourceID
        pref.candidateID = candidate.id
        if let sourceName, !sourceName.isEmpty {
            pref.sourceName = sourceName
        }
        pref.updatedAt = Date()
        preferences[identityKey] = pref
        persist()
    }

    func setQuality(identityKey: String, quality: AudioQuality) {
        var pref = preferences[identityKey] ?? SongPlaybackPreference(updatedAt: Date())
        pref.quality = quality
        pref.updatedAt = Date()
        preferences[identityKey] = pref
        persist()
    }

    /// Removes only the source choice; the quality choice is kept when present.
    func clearSource(identityKey: String) {
        guard var pref = preferences[identityKey] else { return }
        pref.sourceID = nil
        pref.candidateID = nil
        pref.sourceName = nil
        pref.updatedAt = Date()
        if pref.quality == nil {
            preferences.removeValue(forKey: identityKey)
        } else {
            preferences[identityKey] = pref
        }
        persist()
    }

    func clearQuality(identityKey: String) {
        guard var pref = preferences[identityKey] else { return }
        pref.quality = nil
        pref.updatedAt = Date()
        if pref.sourceID == nil {
            preferences.removeValue(forKey: identityKey)
        } else {
            preferences[identityKey] = pref
        }
        persist()
    }

    /// "自动": forget both the source and quality choice for this song.
    func clear(identityKey: String) {
        guard preferences.removeValue(forKey: identityKey) != nil else { return }
        persist()
    }

    func clearAll() {
        preferences.removeAll()
        resolutionStats.removeAll()
        DiskStore.remove(Self.fileName)
    }

    func recordResolution(
        identityKey: String,
        sourceName: String,
        quality: AudioQuality?,
        latencyMs: Int
    ) {
        resolutionStats[identityKey] = PlaybackResolutionStats(
            sourceName: sourceName,
            quality: quality,
            latencyMs: max(1, latencyMs),
            recordedAt: Date()
        )
        // Fill in a missing display name for a chosen source without changing
        // the user's actual choice.
        if var pref = preferences[identityKey], pref.sourceName == nil, !sourceName.isEmpty {
            pref.sourceName = sourceName
            preferences[identityKey] = pref
        }
        persist()
    }

    private func persist() {
        DiskStore.save(
            PlaybackPreferenceSnapshot(preferences: preferences, resolutionStats: resolutionStats),
            to: Self.fileName
        )
    }
}

/// Everything needed to restore the last playback session. The queue keeps
/// each `Track`'s source, quality list and alternates because `Track` is
/// Codable, and `originalQueue` preserves the unshuffled order.
struct PlaybackStateSnapshot: Codable {
    var version: Int = 1
    var queue: [Track]
    var originalQueue: [Track]
    var currentIndex: Int?
    var isShuffled: Bool
    var repeatMode: RepeatMode
    var currentTime: TimeInterval
    var duration: TimeInterval?
    var savedAt: Date
}

