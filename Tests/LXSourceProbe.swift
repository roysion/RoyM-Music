import Foundation
import Darwin

/// Diagnostic probe for real LX Music custom-source scripts.
/// It imports a script through the app's own manager, searches with the app's
/// platform adapters, resolves real candidates and checks the returned stream.
@main
struct LXSourceProbe {
    static func main() async {
        do {
            try await run()
        } catch {
            fputs("LX_SOURCE_PROBE_FAILED \(error)\n", stderr)
            exit(1)
        }
    }

    @MainActor
    static func run() async throws {
        let rawSources = ProcessInfo.processInfo.environment["LX_PROBE_SOURCES"] ?? ""
        let query = ProcessInfo.processInfo.environment["LX_PROBE_QUERY"] ?? "周杰伦"
        let sources = rawSources
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }

        guard !sources.isEmpty else {
            print("PROBE_NO_SOURCES")
            exit(1)
        }

        var working = 0
        for (index, source) in sources.enumerated() {
            print("PROBE_BEGIN \(index + 1)/\(sources.count) \(source)")
            if await probe(source, query: query) {
                working += 1
            }
        }

        print("LX_SOURCE_PROBE_DONE working=\(working)/\(sources.count) query=\(query)")
        if working == 0 {
            exit(1)
        }
    }

    @MainActor
    private static func probe(_ source: String, query: String) async -> Bool {
        let manager = LXSourceManager()
        let registry = SourceRegistry()
        registry.lxSources = manager
        var resolvedAny = false

        defer {
            manager.reset()
            registry.reset()
        }

        guard let url = URL(string: source) else {
            print("PROBE_IMPORT_FAIL invalid-url=\(source)")
            return false
        }

        do {
            let record = try await manager.importScript(from: url)
            print("PROBE_IMPORT_OK name=\(record.metadata.name) version=\(record.metadata.version)")

            let platforms = manager.availablePlatforms
            let platformSummary = platforms.map { platform in
                let qualities = manager.qualities(for: platform)
                    .map(\.rawValue)
                    .joined(separator: "/")
                return "\(platform.rawValue):\(qualities)"
            }.joined(separator: "|")
            print("PROBE_PLATFORMS \(platformSummary)")

            guard !platforms.isEmpty else {
                print("PROBE_NO_MUSIC_URL_PLATFORMS name=\(record.metadata.name)")
                return false
            }

            let outcome = await registry.searchAll(
                query: query,
                limitPerSource: 5,
                includeDemo: false
            )
            let failures = outcome.failures
                .map { "\($0.sourceName):\($0.message)" }
                .joined(separator: " | ")
            print("PROBE_SEARCH tracks=\(outcome.tracks.count) failures=\(failures)")

            for platform in platforms {
                let supportedQualities = manager.qualities(for: platform)
                let qualityPlan = appQualityPlan(supported: supportedQualities)
                let candidates = candidatePayloads(for: platform, in: outcome.tracks)
                print(
                    "PROBE_PLATFORM platform=\(platform.rawValue) qualities=\(qualityPlan.map(\.rawValue).joined(separator: "/")) candidates=\(candidates.count)"
                )

                if candidates.isEmpty {
                    print("PROBE_PLATFORM_NO_RESULTS platform=\(platform.rawValue)")
                    continue
                }

                var resolvedPlatform = false
                for (candidateIndex, pair) in candidates.prefix(2).enumerated() {
                    if resolvedPlatform { break }
                    let (track, payload) = pair
                    for quality in qualityPlan {
                        if resolvedPlatform { break }
                        do {
                            if let resolved = try await manager.resolve(lx: payload, quality: quality) {
                                print(
                                    "PROBE_RESOLVE_OK platform=\(platform.rawValue) candidate=\(candidateIndex + 1) title=\(track.title) artist=\(track.artist) quality=\(quality.rawValue) url=\(safeURL(resolved.url)) headerKeys=\(resolved.headers.keys.sorted().joined(separator: ","))"
                                )
                                let audio = await verifyAudio(url: resolved.url, headers: resolved.headers)
                                print("PROBE_AUDIO platform=\(platform.rawValue) \(audio)")
                                resolvedAny = true
                                resolvedPlatform = true
                            }
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            print(
                                "PROBE_RESOLVE_FAIL platform=\(platform.rawValue) candidate=\(candidateIndex + 1) title=\(track.title) quality=\(quality.rawValue) error=\(error.localizedDescription)"
                            )
                        }
                    }
                }

                if !resolvedPlatform {
                    print("PROBE_PLATFORM_NO_RESOLVE platform=\(platform.rawValue)")
                }
            }

            if resolvedAny,
               let firstTrack = outcome.tracks.first(where: { track in
                   track.allCandidates.contains(where: { $0.lx != nil })
               }) {
                do {
                    let resolved = try await registry.resolveRemote(
                        track: firstTrack,
                        preferredQuality: .high
                    )
                    print(
                        "PROBE_REGISTRY_OK title=\(firstTrack.title) source=\(resolved.sourceName) quality=\(resolved.quality?.rawValue ?? "?") url=\(safeURL(resolved.url))"
                    )
                    let audio = await verifyAudio(url: resolved.url, headers: resolved.headers)
                    print("PROBE_REGISTRY_AUDIO \(audio)")
                    resolvedAny = true
                } catch {
                    print("PROBE_REGISTRY_FAIL title=\(firstTrack.title) error=\(error.localizedDescription)")
                }
            }

            if !resolvedAny {
                print("PROBE_SOURCE_NO_RESOLVE name=\(record.metadata.name)")
            }
            return resolvedAny
        } catch {
            print("PROBE_IMPORT_FAIL url=\(safeURL(url)) error=\(error.localizedDescription)")
            return false
        }
    }

    /// Mirrors SourceRegistry.resolveRemote's preferred-quality order for a
    /// single source candidate (high, lower qualities, then higher-only).
    private static func appQualityPlan(supported: [AudioQuality]) -> [AudioQuality] {
        let preferred = AudioQuality.high
        var plan: [AudioQuality] = []
        for quality in [preferred] + AudioQuality.allCases.filter({ $0 < preferred }).sorted(by: >)
            where supported.contains(quality) {
            plan.append(quality)
        }
        if !AudioQuality.allCases
            .filter({ $0 <= preferred })
            .contains(where: supported.contains) {
            plan.append(contentsOf: supported.filter { $0 > preferred }.sorted(by: <))
        }
        if plan.isEmpty {
            plan = supported.sorted(by: <)
        }
        return plan
    }

    private static func candidatePayloads(
        for platform: LXPlatform,
        in tracks: [Track]
    ) -> [(Track, LXTrackPayload)] {
        var result: [(Track, LXTrackPayload)] = []
        var seenTracks: Set<String> = []
        for track in tracks {
            guard seenTracks.insert(track.identityKey).inserted else { continue }
            guard let candidate = track.allCandidates.first(where: { $0.lx?.platform == platform }),
                  let payload = candidate.lx else {
                continue
            }
            result.append((track, payload))
        }
        return result
    }

    private static func safeURL(_ url: URL) -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.host ?? "?"
        }
        let path = components.path
        let suffix = path.count > 90 ? String(path.prefix(90)) + "…" : path
        return "\(components.scheme ?? "?")://\(components.host ?? "?")\(suffix)"
    }

    private static func verifyAudio(url: URL, headers: [String: String]) async -> String {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.setValue("bytes=0-8191", forHTTPHeaderField: "Range")
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        if request.value(forHTTPHeaderField: "User-Agent") == nil {
            request.setValue(
                "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15",
                forHTTPHeaderField: "User-Agent"
            )
        }

        do {
            let result = try await RangeAudioProbe(request: request, maxBytes: 8192).run()
            let prefix = result.data.prefix(16).map { String(format: "%02x", $0) }.joined(separator: " ")
            let ascii = String(data: result.data.prefix(80), encoding: .utf8)?
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ") ?? ""
            return "status=\(result.statusCode) type=\(result.contentType) bytes=\(result.data.count) prefix=\(prefix) ascii=\(String(ascii.prefix(60)))"
        } catch {
            return "error=\(error.localizedDescription)"
        }
    }
}

private struct AudioProbeOutcome {
    let statusCode: Int
    let contentType: String
    let data: Data
}

private final class RangeAudioProbe: NSObject, URLSessionDataDelegate {
    private let request: URLRequest
    private let maxBytes: Int
    private var data = Data()
    private var response: HTTPURLResponse?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var continuation: CheckedContinuation<AudioProbeOutcome, Error>?

    init(request: URLRequest, maxBytes: Int) {
        self.request = request
        self.maxBytes = maxBytes
    }

    func run() async throws -> AudioProbeOutcome {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 20
            configuration.timeoutIntervalForResource = 30
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            let session = URLSession(
                configuration: configuration,
                delegate: self,
                delegateQueue: nil
            )
            self.session = session
            let task = session.dataTask(with: request)
            self.task = task
            task.resume()
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        self.response = response as? HTTPURLResponse
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let remaining = maxBytes - self.data.count
        if remaining > 0 {
            self.data.append(data.prefix(remaining))
        }
        if self.data.count >= maxBytes {
            task?.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let continuation else { return }
        self.continuation = nil
        if let error, (error as NSError).code != NSURLErrorCancelled {
            continuation.resume(throwing: error)
        } else {
            let outcome = AudioProbeOutcome(
                statusCode: response?.statusCode ?? 0,
                contentType: response?.value(forHTTPHeaderField: "Content-Type") ?? "",
                data: data
            )
            continuation.resume(returning: outcome)
        }
        session.invalidateAndCancel()
        self.session = nil
    }
}
