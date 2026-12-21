import Foundation
import Darwin

@main
struct LXRegistrySmoke {
    @MainActor
    static func run() async throws {
        let audioURL = "https://raw.githubusercontent.com/roysion/RoyM-Music/main/RoyMMusic/Resources/Demo/audio/demo_backlight.mp3"
        let manager = LXSourceManager()
        let fixture = """
        /**
         * @name registry-smoke
         * @version 1.0.0
         */
        lx.on(lx.EVENT_NAMES.request, async (payload) => {
          return '\(audioURL)'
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
        guard resolved.url.absoluteString == audioURL,
              resolved.sourceName == LXPlatform.kw.title,
              resolved.quality == .standard else {
            throw RegistrySmokeError(
                "SourceRegistry resolved the wrong playback: \(resolved.url) \(resolved.sourceName)"
            )
        }

        var coverTrack = Track.from(candidate: candidate)
        coverTrack.merge(
            candidate: TrackCandidate(
                sourceID: LXPlatform.kg.sourceID,
                remoteID: "1",
                title: "Registry Smoke",
                artist: "Tester",
                album: "",
                duration: nil,
                coverURL: "https://example.com/cover.jpg",
                qualities: [.standard],
                lx: LXTrackPayload(
                    platform: .kg,
                    songID: "1",
                    musicInfoJSON: "{}"
                )
            )
        )
        guard coverTrack.coverURL == "https://example.com/cover.jpg",
              coverTrack.coverImageURL?.absoluteString == "https://example.com/cover.jpg" else {
            throw RegistrySmokeError("Merged LX candidates did not fill the missing cover")
        }
        var legacyCoverTrack = coverTrack
        legacyCoverTrack.coverURL = nil
        guard legacyCoverTrack.coverImageURL?.absoluteString == "https://example.com/cover.jpg" else {
            throw RegistrySmokeError("Track cover did not fall back to an alternate candidate")
        }
        print("LX_COVER_MERGE_OK")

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
        guard liveResolved.url.absoluteString == audioURL else {
            throw RegistrySmokeError("Live LX track resolved to \(liveResolved.url)")
        }
        print("LX_REGISTRY_SEARCH_RESOLVE_OK \(liveTrack.title) -> \(liveResolved.url.absoluteString)")

        let homeFeed = HomeFeedStore()
        await homeFeed.refresh(registry: registry)
        guard let hero = homeFeed.hero,
              hero.kind == .remote,
              hero.coverImageURL != nil,
              !homeFeed.isDemoFallback,
              !homeFeed.sections.isEmpty else {
            throw RegistrySmokeError(
                "Home feed did not update from the imported source: hero=\(String(describing: homeFeed.hero)) sections=\(homeFeed.sections.count)"
            )
        }
        print(
            "LX_HOME_FEED_OK hero=\(hero.title) sections=\(homeFeed.sections.map(\.title).joined(separator: ","))"
        )

        let fallbackManager = LXSourceManager()
        let deadFixture = """
        /**
         * @name fallback-dead
         * @version 1.0.0
         */
        lx.on(lx.EVENT_NAMES.request, async (payload) => {
          return 'https://roym-dead-source.invalid/dead.mp3'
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
        let goodFixture = """
        /**
         * @name fallback-good
         * @version 1.0.0
         */
        lx.on(lx.EVENT_NAMES.request, async (payload) => {
          return '\(audioURL)'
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
        _ = try await fallbackManager.importScript(text: deadFixture)
        _ = try await fallbackManager.importScript(text: goodFixture)
        let fallbackResolved = try await fallbackManager.resolve(
            lx: payload,
            quality: .standard
        )
        guard fallbackResolved?.url.absoluteString == audioURL else {
            throw RegistrySmokeError("LX manager did not fall back from a dead stream URL")
        }
        let deadItem = fallbackManager.items.first {
            $0.record.metadata.name == "fallback-dead"
        }
        guard deadItem?.lastPlaybackError != nil else {
            throw RegistrySmokeError("Dead LX source did not record its playback error")
        }
        print("LX_STREAM_FALLBACK_OK")
        fallbackManager.reset()

        let demoRegistry = SourceRegistry()
        let demoSearch = await demoRegistry.searchAll(query: "霓虹", limitPerSource: 2)
        guard demoSearch.tracks.contains(where: { $0.kind == .demo }) else {
            throw RegistrySmokeError("Demo source did not produce demo search results")
        }
        let originalSignature = demoRegistry.homeSourceSignature
        demoRegistry.removeBuiltinSource()
        guard !demoRegistry.isBuiltinSourceEnabled,
              demoRegistry.homeSourceSignature != originalSignature else {
            throw RegistrySmokeError("Removing the demo source did not change source state")
        }
        let afterRemoval = await demoRegistry.searchAll(query: "霓虹", limitPerSource: 2)
        guard !afterRemoval.tracks.contains(where: { $0.kind == .demo }) else {
            throw RegistrySmokeError("Removed demo source still produced demo search results")
        }
        let reloaded = SourceRegistry()
        guard !reloaded.isBuiltinSourceEnabled else {
            throw RegistrySmokeError("Demo source removal did not persist")
        }
        let emptyFeed = HomeFeedStore()
        await emptyFeed.refresh(registry: demoRegistry)
        guard emptyFeed.hero == nil,
              emptyFeed.sections.isEmpty,
              emptyFeed.errorMessage == nil,
              !emptyFeed.isLoading else {
            throw RegistrySmokeError("Home feed did not become empty after the demo source was removed")
        }
        demoRegistry.restoreBuiltinSource()
        let demoFeed = HomeFeedStore()
        await demoFeed.refresh(registry: demoRegistry)
        guard demoFeed.isDemoFallback,
              demoFeed.hero?.kind == .demo,
              !demoFeed.sections.isEmpty else {
            throw RegistrySmokeError("Home feed did not return to the demo source after restoring it")
        }
        print("LX_DEMO_SOURCE_DELETE_OK")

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
