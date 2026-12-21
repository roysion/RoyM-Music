import Foundation
import Darwin

@main
struct LXRegistrySmoke {
    @MainActor
    static func run() async throws {
        let manager = LXSourceManager()
        let fixture = """
        /**
         * @name registry-smoke
         * @version 1.0.0
         */
        lx.on(lx.EVENT_NAMES.request, async (payload) => {
          return 'https://example.com/' + payload.info.musicInfo.songmid
        })
        lx.send(lx.EVENT_NAMES.inited, {
          sources: {
            kw: {
              type: 'music',
              actions: ['musicUrl'],
              qualitys: ['128k', '320k']
            }
          }
        })
        """
        _ = try await manager.importScript(text: fixture)

        let registry = SourceRegistry()
        registry.lxSources = manager

        let payload = LXTrackPayload(
            platform: .kw,
            songID: "1",
            musicInfoJSON: #"{"songmid":"73"}"#
        )
        let candidate = TrackCandidate(
            sourceID: LXPlatform.kw.sourceID,
            remoteID: "1",
            title: "Registry Smoke",
            artist: "Tester",
            album: "",
            duration: nil,
            coverURL: nil,
            qualities: [.standard, .high],
            lx: payload
        )
        let track = Track.from(candidate: candidate)
        guard track.primaryCandidate?.lx == payload else {
            throw RegistrySmokeError("Track did not preserve the LX payload")
        }

        let resolved = try await registry.resolveRemote(
            track: track,
            preferredQuality: .standard
        )
        guard resolved.url.absoluteString == "https://example.com/73",
              resolved.sourceName == LXPlatform.kw.title,
              resolved.quality == .standard else {
            throw RegistrySmokeError(
                "SourceRegistry resolved the wrong playback: \(resolved.url) \(resolved.sourceName)"
            )
        }

        let searchOutcome = await registry.searchAll(query: "周杰伦", limitPerSource: 2)
        guard let liveTrack = searchOutcome.tracks.first(where: { $0.sourceID == LXPlatform.kw.sourceID }),
              liveTrack.primaryCandidate?.lx != nil else {
            throw RegistrySmokeError(
                "SourceRegistry search did not produce an LX track: \(searchOutcome.failures)"
            )
        }
        let liveResolved = try await registry.resolveRemote(
            track: liveTrack,
            preferredQuality: .standard
        )
        guard liveResolved.url.host == "example.com" else {
            throw RegistrySmokeError("Live LX track resolved to \(liveResolved.url)")
        }
        print("LX_REGISTRY_SEARCH_RESOLVE_OK \(liveTrack.title) -> \(liveResolved.url.absoluteString)")

        registry.reset()
        manager.reset()
        print("LX_REGISTRY_SMOKE_OK \(resolved.url.absoluteString)")
    }

    static func main() async {
        do {
            try await run()
        } catch {
            fputs("LX_REGISTRY_SMOKE_FAILED \(error)\n", stderr)
            exit(1)
        }
    }
}

struct RegistrySmokeError: Error, CustomStringConvertible {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var description: String { message }
}
