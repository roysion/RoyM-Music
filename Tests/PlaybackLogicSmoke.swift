import Foundation

@main
struct PlaybackLogicSmoke {
    @MainActor
    static func main() {
        do {
            try run()
            print("PLAYBACK_LOGIC_SMOKE_OK")
        } catch {
            fputs("PLAYBACK_LOGIC_SMOKE_FAILED \(error)\n", stderr)
            exit(1)
        }
    }

    @MainActor
    private static func run() throws {
        let storeFile = PlaybackPreferenceStore.fileName
        DiskStore.remove(storeFile)
        defer { DiskStore.remove(storeFile) }

        let a = TrackCandidate(
            sourceID: "logic-source-a",
            remoteID: "a1",
            title: "测试歌曲",
            artist: "测试歌手",
            album: "测试专辑",
            duration: 200,
            coverURL: nil,
            qualities: [.standard, .lossless]
        )
        let b = TrackCandidate(
            sourceID: "logic-source-b",
            remoteID: "b1",
            title: "测试歌曲",
            artist: "测试歌手",
            album: "测试专辑",
            duration: 200,
            coverURL: nil,
            qualities: [.high]
        )
        var track = Track.from(candidate: a)
        track.alternates = [b]

        let store = PlaybackPreferenceStore()
        store.clearAll()
        store.setSource(identityKey: track.identityKey, candidate: b, sourceName: "音源B")
        store.setQuality(identityKey: track.identityKey, quality: .lossless)
        store.recordResolution(
            identityKey: track.identityKey,
            sourceName: "音源B",
            quality: .lossless,
            latencyMs: 123
        )

        guard let preference = store.preference(for: track.identityKey),
              preference.sourceID == b.sourceID,
              preference.candidateID == b.id,
              preference.quality == .lossless,
              store.stats(for: track.identityKey)?.latencyMs == 123 else {
            throw PlaybackLogicError("preference store did not save source/quality/latency")
        }
        let promoted = store.applyingSourcePreference(to: track)
        guard promoted.primaryCandidate?.id == b.id,
              promoted.alternates.contains(where: { $0.id == a.id }) else {
            throw PlaybackLogicError("saved source was not promoted with alternates preserved")
        }

        let reloaded = PlaybackPreferenceStore()
        guard reloaded.preference(for: track.identityKey)?.quality == .lossless,
              reloaded.matchingCandidate(for: track)?.id == b.id else {
            throw PlaybackLogicError("preference store did not reload from disk")
        }

        let snapshot = PlaybackStateSnapshot(
            queue: [promoted, track],
            originalQueue: [track, promoted],
            currentIndex: 0,
            isShuffled: false,
            repeatMode: .all,
            currentTime: 42.5,
            duration: 200,
            savedAt: Date()
        )
        let data = try JSONEncoder().encode(snapshot)
        let restored = try JSONDecoder().decode(PlaybackStateSnapshot.self, from: data)
        guard restored.queue.count == 2,
              restored.queue[0].primaryCandidate?.id == b.id,
              restored.queue[0].alternates.contains(where: { $0.id == a.id }),
              restored.originalQueue.count == 2,
              restored.currentIndex == 0,
              restored.repeatMode == .all,
              restored.currentTime == 42.5 else {
            throw PlaybackLogicError("queue snapshot did not preserve candidates, index or repeat")
        }

        reloaded.clearSource(identityKey: track.identityKey)
        guard reloaded.preference(for: track.identityKey)?.quality == .lossless,
              reloaded.preference(for: track.identityKey)?.sourceID == nil else {
            throw PlaybackLogicError("auto source reset should preserve the quality choice")
        }
        reloaded.clearQuality(identityKey: track.identityKey)
        guard reloaded.preference(for: track.identityKey) == nil else {
            throw PlaybackLogicError("clearing both dimensions should remove the preference")
        }

        let cacheState: PlaybackCacheState = .ready
        guard cacheState == .ready || cacheState == .preparing || cacheState == .failed else {
            throw PlaybackLogicError("unexpected cache state")
        }
    }
}

struct PlaybackLogicError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
