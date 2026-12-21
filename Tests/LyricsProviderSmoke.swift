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
              decoded.searchLimit == 20 else {
            throw LyricsSmokeError("Legacy settings did not migrate with online lyrics enabled")
        }
        let encoded = try JSONEncoder().encode(decoded)
        let roundTripped = try JSONDecoder().decode(AppSettings.self, from: encoded)
        guard roundTripped.useOnlineLyrics else {
            throw LyricsSmokeError("Online lyrics setting did not survive a settings round trip")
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
