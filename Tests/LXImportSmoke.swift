import Foundation
import Darwin

@main
struct LXImportSmoke {
    @MainActor
    static func run() async throws {
        let audioURL = "https://raw.githubusercontent.com/roysion/RoyM-Music/main/RoyMMusic/Resources/Demo/audio/demo_backlight.mp3"
        let manager = LXSourceManager()
        let fixture = """
        /**
         * @name import-smoke
         * @description import smoke fixture
         * @version 1.2.3
         * @author smoke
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

        let first = try await manager.importScript(text: fixture)
        guard first.metadata.name == "import-smoke",
              first.metadata.description == "import smoke fixture",
              first.metadata.version == "1.2.3",
              first.metadata.author == "smoke" else {
            throw ImportSmokeError("metadata mismatch: \(first.metadata)")
        }
        guard manager.items.count == 1,
              manager.items[0].state == .ready else {
            throw ImportSmokeError("fixture item was not added as ready")
        }
        guard manager.availablePlatforms == [.kw],
              manager.qualities(for: .kw) == [.standard, .high] else {
            throw ImportSmokeError("unexpected fixture platform availability")
        }
        print("IMPORT_TEXT_OK \(first.metadata.name) v\(first.metadata.version)")

        let resolvePayload = LXTrackPayload(
            platform: .kw,
            songID: "1",
            musicInfoJSON: #"{"songmid":"7"}"#
        )
        guard let resolved = try await manager.resolve(lx: resolvePayload, quality: .standard),
              resolved.url.absoluteString == audioURL else {
            throw ImportSmokeError("manager did not resolve the fixture musicUrl")
        }
        print("MANAGER_RESOLVE_OK")

        let searchOutcome = await manager.searchAll(query: "周杰伦", limit: 2)
        guard searchOutcome.failures.isEmpty,
              let candidate = searchOutcome.candidates.first,
              candidate.sourceID == LXPlatform.kw.sourceID,
              candidate.lx?.platform == .kw,
              candidate.qualities == [.standard, .high] else {
            throw ImportSmokeError(
                "manager search mapping mismatch: failures=\(searchOutcome.failures) count=\(searchOutcome.candidates.count)"
            )
        }
        guard let coverURL = candidate.coverURL, !coverURL.isEmpty else {
            throw ImportSmokeError("Kuwo search results did not include a cover URL")
        }
        print("MANAGER_SEARCH_COVER_OK \(coverURL)")
        print("MANAGER_SEARCH_OK \(searchOutcome.candidates.count)")

        _ = try await manager.importScript(text: fixture)
        guard manager.items.count == 1 else {
            throw ImportSmokeError("same-name reimport did not replace the existing item")
        }
        print("IMPORT_REPLACE_OK")

        if let rawURL = ProcessInfo.processInfo.environment["LX_IMPORT_URL"],
           let url = URL(string: rawURL) {
            manager.reset()
            let record = try await manager.importScript(from: url)
            print("IMPORT_URL_OK \(record.metadata.name) v\(record.metadata.version)")
            guard record.metadata.name == "野花🌷", record.metadata.version == "1" else {
                throw ImportSmokeError("unexpected imported source metadata: \(record.metadata)")
            }
            let platforms = manager.availablePlatforms.map { $0.rawValue }.joined(separator: ",")
            let importedPlatforms = Set(manager.availablePlatforms)
            let legacyPlatforms: Set<LXPlatform> = [.kw, .kg, .tx, .wy, .mg]
            guard importedPlatforms.isSuperset(of: legacyPlatforms),
                  importedPlatforms.isSubset(of: Set(LXPlatform.allCases)),
                  manager.qualities(for: .kw) == [.standard] else {
                throw ImportSmokeError("unexpected imported platform support: \(platforms)")
            }
            print("IMPORT_FLOWER_OK platforms=\(platforms)")
        }

        manager.reset()
    }

    static func main() async {
        do {
            try await run()
            print("LX_IMPORT_SMOKE_OK")
        } catch {
            fputs("LX_IMPORT_SMOKE_FAILED \(error)\n", stderr)
            exit(1)
        }
    }
}

struct ImportSmokeError: Error, CustomStringConvertible {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var description: String { message }
}
