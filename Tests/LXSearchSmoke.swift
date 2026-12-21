import Foundation
import Darwin

@main
struct LXSearchSmoke {
    static func main() async {
        let query = ProcessInfo.processInfo.environment["LX_SMOKE_QUERY"] ?? "周杰伦"
        var failures = 0

        for platform in LXPlatform.allCases {
            var lastError: Error?
            var succeeded = false
            for attempt in 0..<2 {
                do {
                    let results = try await LXPlatformSearch.search(
                        platform: platform,
                        query: query,
                        limit: 3
                    )
                    if results.isEmpty {
                        throw SmokeSearchError("empty result")
                    }
                    let first = results[0]
                    print(
                        "SEARCH_OK \(platform.rawValue) count=\(results.count) "
                            + "first=\(first.title) artist=\(first.artist) id=\(first.songID) "
                            + "cover=\(first.coverURL ?? "nil")"
                    )
                    if platform == .kw,
                       results.allSatisfy({ ($0.coverURL ?? "").isEmpty }) {
                        throw SmokeSearchError("kw results did not include any cover URL")
                    }
                    succeeded = true
                    break
                } catch {
                    lastError = error
                    if attempt == 0 {
                        try? await Task.sleep(nanoseconds: 800_000_000)
                    }
                }
            }
            if !succeeded {
                failures += 1
                print("SEARCH_FAILED \(platform.rawValue) \(lastError?.localizedDescription ?? "unknown error")")
                if let lastError {
                    print("SEARCH_DETAIL \(platform.rawValue) \(lastError)")
                }
            }
        }

        if failures > 0 {
            print("LX_SEARCH_SMOKE_FAILED \(failures)")
            exit(1)
        }
        print("LX_SEARCH_SMOKE_OK")
    }
}

struct SmokeSearchError: LocalizedError {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? { message }
}
