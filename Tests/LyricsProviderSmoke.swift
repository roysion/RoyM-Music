import Foundation
import Darwin

@main
struct LyricsProviderSmoke {
    static func main() async {
        do {
            try await run()
            print("LYRICS_SMOKE_OK")
        } catch {
            fputs("LYRICS_SMOKE_FAILED \(error)\n", stderr)
            exit(1)
        }
    }

    static func run() async throws {
        let provider = LRCLIBLyricsProvider(
            userAgent: "RoyMMusic/1.4.0 (https://github.com/roysion/RoyM-Music)"
        )

        let qingtian = try await provider.lyrics(
            for: makeTrack(
                title: "晴天",
                artist: "周杰伦",
                album: "叶惠美",
                duration: 270
            )
        )
        guard let qingtian, !qingtian.isEmpty, qingtian.isSynced else {
            throw LyricsSmokeError("LRCLIB exact lookup did not return synced lyrics for 晴天")
        }
        print("LYRICS_EXACT_OK lines=\(qingtian.lines.count)")

        let wuding = try await provider.lyrics(
            for: makeTrack(
                title: "屋顶",
                artist: "周杰伦、温岚、吴宗宪",
                album: "",
                duration: 319
            )
        )
        guard let wuding, !wuding.isEmpty, wuding.isSynced else {
            throw LyricsSmokeError("LRCLIB title search fallback did not return synced lyrics for 屋顶")
        }
        print("LYRICS_SEARCH_OK lines=\(wuding.lines.count)")

        let legacyJSON = """
        {"preferredQuality":"320k","appearance":"system","accent":"aurora","showTranslation":true,"searchLimit":20}
        """
        let decoded = try JSONDecoder().decode(
            AppSettings.self,
            from: Data(legacyJSON.utf8)
        )
        guard decoded.useOnlineLyrics,
              decoded.preferredQuality == .high,
              decoded.searchLimit == 20,
              decoded.showTranslationInPreview,
              decoded.coverLyricsLineCount == 2,
              decoded.lyricsOffset == 0,
              decoded.audioEffect == .off,
              decoded.audioWorkbenchValues == .flat,
              !decoded.audioWorkbenchBypassed,
              decoded.playerEdgeSwipeBackEnabled,
              decoded.playerVerticalSwipeEnabled,
              decoded.playerSwipeDownToDismissEnabled,
              decoded.backgroundDownloadsEnabled,
              !decoded.downloadsWiFiOnly,
              decoded.downloadsPauseInLowPowerMode,
              decoded.downloadNotificationsEnabled,
              decoded.onboardingCompleted else {
            throw LyricsSmokeError("Legacy settings did not migrate with online lyrics enabled")
        }
        let encoded = try JSONEncoder().encode(decoded)
        let roundTripped = try JSONDecoder().decode(AppSettings.self, from: encoded)
        guard roundTripped.useOnlineLyrics else {
            throw LyricsSmokeError("Online lyrics setting did not survive a settings round trip")
        }
        let clamped = AudioWorkbenchValues(
            gains: [99, -99, 0, 4, -4],
            preamp: 30,
            reverbMix: 3,
            surroundMix: -3
        )
        guard clamped.gains[0] == 12,
              clamped.gains[1] == -12,
              clamped.preamp == 12,
              clamped.reverbMix == 0.5,
              clamped.surroundMix == 0,
              clamped.normalized == clamped else {
            throw LyricsSmokeError("Audio workbench did not clamp its documented ranges")
        }
        var workbenchSettings = decoded
        workbenchSettings.audioEffect = .custom
        workbenchSettings.audioWorkbenchValues = clamped
        workbenchSettings.audioWorkbenchBypassed = true
        workbenchSettings.audioEffectCustomPresets = [
            AudioCustomPreset(name: " 夜航 ", values: clamped)
        ]
        workbenchSettings.coverLyricsLineCount = 3
        workbenchSettings.lyricsOffset = 1.5
        workbenchSettings.showTranslationInPreview = false
        workbenchSettings.playerEdgeSwipeBackEnabled = false
        workbenchSettings.playerVerticalSwipeEnabled = false
        workbenchSettings.playerSwipeDownToDismissEnabled = false
        workbenchSettings.backgroundDownloadsEnabled = false
        workbenchSettings.downloadsWiFiOnly = true
        workbenchSettings.downloadsPauseInLowPowerMode = false
        workbenchSettings.downloadNotificationsEnabled = false
        workbenchSettings.onboardingCompleted = true
        let workbenchData = try JSONEncoder().encode(workbenchSettings)
        let restored = try JSONDecoder().decode(AppSettings.self, from: workbenchData)
        guard restored.audioEffect == .custom,
              restored.audioWorkbenchValues == clamped,
              restored.audioWorkbenchBypassed,
              restored.audioEffectCustomPresets.first?.name == "夜航",
              restored.audioEffectCustomPresets.first?.values == clamped,
              restored.coverLyricsLineCount == 3,
              restored.lyricsOffset == 1.5,
              !restored.showTranslationInPreview,
              !restored.playerEdgeSwipeBackEnabled,
              !restored.playerVerticalSwipeEnabled,
              !restored.playerSwipeDownToDismissEnabled,
              !restored.backgroundDownloadsEnabled,
              restored.downloadsWiFiOnly,
              !restored.downloadsPauseInLowPowerMode,
              !restored.downloadNotificationsEnabled,
              restored.onboardingCompleted else {
            throw LyricsSmokeError("Audio workbench and lyric settings did not round trip")
        }
        print("LYRICS_SETTINGS_MIGRATION_OK")
    }

    private static func makeTrack(
        title: String,
        artist: String,
        album: String,
        duration: TimeInterval
    ) -> Track {
        Track.from(
            candidate: TrackCandidate(
                sourceID: "lrclib-smoke",
                remoteID: UUID().uuidString,
                title: title,
                artist: artist,
                album: album,
                duration: duration,
                coverURL: nil,
                qualities: [.standard]
            )
        )
    }
}

struct LyricsSmokeError: LocalizedError {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? { message }
}
