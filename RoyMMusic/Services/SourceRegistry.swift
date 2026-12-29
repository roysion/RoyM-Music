import Foundation
import Combine

enum MirrorStatus: Sendable {
    case unknown
    case reachable
    case unreachable
}

struct MirrorHealth: Hashable, Sendable {
    var latencyMs: Int?
    var lastChecked: Date?
    var lastSuccess: Date?
    var lastError: String?
    var consecutiveFailures: Int = 0

    var status: MirrorStatus {
        guard lastChecked != nil else { return .unknown }
        return lastError == nil ? .reachable : .unreachable
    }
}

struct HealthSummary: Sendable {
    let sourceCount: Int
    let lineCount: Int
    let reachableCount: Int
    let averageLatencyMs: Int?
}

/// Owns the user's source configurations, their mirror health and the routing logic.
/// Search and stream calls always walk mirror candidates in routed order and record
/// the outcome so subsequent requests automatically avoid slow or broken lines.
@MainActor
final class SourceRegistry: ObservableObject {
    @Published private(set) var sources: [MusicSourceConfig] = []
    @Published private(set) var disabledSourceIDs: Set<String> = []
    @Published private(set) var health: [String: MirrorHealth] = [:]
    @Published private(set) var isTesting = false
    @Published private(set) var preferredMirrors: [String: String] = [:]
    @Published private(set) var demoSourceRemoved = false
    @Published var autoRoute: Bool = true {
        didSet { persistState() }
    }
    var lxSources: LXSourceManager? {
        didSet {
            lxObservation?.cancel()
            invalidatePlaybackCandidateCache()
            guard let lxSources else {
                lxObservation = nil
                return
            }
            lxObservation = lxSources.objectWillChange.sink { [weak self] _ in
                self?.objectWillChange.send()
            }
        }
    }

    /// Imported MusicFree plugins. Search, stream resolution and lyrics are
    /// routed through this manager exactly like LX custom sources.
    var musicFreeSources: MusicFreeSourceManager? {
        didSet {
            musicFreeObservation?.cancel()
            invalidatePlaybackCandidateCache()
            guard let musicFreeSources else {
                musicFreeObservation = nil
                return
            }
            musicFreeObservation = musicFreeSources.objectWillChange.sink { [weak self] _ in
                self?.objectWillChange.send()
            }
        }
    }

    static let builtinSourceName = String(localized: "RoyM音乐示例音源")
    static let builtinSourceSummary = String(
        localized: "8 首原创合成曲目 · 离线可用 · 可随时删除或恢复"
    )

    private struct SourceState: Codable {
        var autoRoute: Bool = true
        var preferredMirrors: [String: String] = [:]
        var disabledSourceIDs: [String] = []
        var demoSourceRemoved: Bool? = false
    }

    private struct ProbeRequest: Sendable {
        let source: MusicSourceConfig
        let mirror: SourceMirror
    }

    private struct ProbeOutcome: Sendable {
        let sourceID: String
        let baseURL: String
        let latencyMs: Int?
        let errorMessage: String?
    }

    private struct SourceBatchOutcome: Sendable {
        let sourceID: String
        let sourceName: String
        let order: Int
        let candidates: [TrackCandidate]
        let errorMessage: String?
    }

    private struct MirrorPayload {
        let json: Any?
        let rawString: String?
        let mirror: SourceMirror
        let latencyMs: Int
    }

    private var lxObservation: AnyCancellable?
    private var musicFreeObservation: AnyCancellable?

    private struct PlaybackCandidateCacheEntry {
        let signature: String
        let candidates: [TrackCandidate]
        let storedAt: Date
    }

    private static let playbackCandidateCacheLimit = 64
    private var playbackCandidateCache: [String: PlaybackCandidateCacheEntry] = [:]
    private var playbackCandidateCacheSignature: String?

    init() {
        if let saved = DiskStore.load([MusicSourceConfig].self, from: "sources.json") {
            sources = saved
        }
        if let state = DiskStore.load(SourceState.self, from: "source-state.json") {
            autoRoute = state.autoRoute
            preferredMirrors = state.preferredMirrors
            disabledSourceIDs = Set(state.disabledSourceIDs)
            demoSourceRemoved = state.demoSourceRemoved ?? false
        }
    }

    // MARK: - Lookup

    func source(withID id: String) -> MusicSourceConfig? {
        sources.first { $0.id == id }
    }

    func isEnabled(_ id: String) -> Bool {
        !disabledSourceIDs.contains(id)
    }

    var enabledSources: [MusicSourceConfig] {
        sources.filter { isEnabled($0.id) }
    }

    var onlineSourceCount: Int {
        enabledSources.count
            + (lxSources?.availablePlatforms.count ?? 0)
            + (musicFreeSources?.availableSourceCount ?? 0)
    }

    var isBuiltinSourceEnabled: Bool {
        !demoSourceRemoved
    }

    /// Stable signature used by the home feed to refresh when the set of
    /// playable sources, platform adapters or built-in demo availability changes.
    var homeSourceSignature: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let sourceData = (try? encoder.encode(enabledSources)) ?? Data()
        let sourceSignature = sourceData.base64EncodedString()
        let lxSignature = lxSources?.availablePlatforms.map(\.rawValue).joined(separator: ",") ?? ""
        let musicFreeSignature = musicFreeSources?.sourceSignature ?? ""
        return "\(demoSourceRemoved ? "0" : "1")|\(sourceSignature)|\(lxSignature)|\(musicFreeSignature)"
    }

    func displayName(for sourceID: String?) -> String {
        guard let sourceID else { return String(localized: "未知音源") }
        if sourceID == MusicSourceConfig.demoSourceID { return SourceRegistry.builtinSourceName }
        if sourceID == "local" { return String(localized: "本地音乐") }
        if let source = source(withID: sourceID) { return source.name }
        if let platform = LXPlatform.fromSourceID(sourceID) { return platform.title }
        if let name = musicFreeSources?.displayName(forSourceID: sourceID) { return name }
        if sourceID.hasPrefix(MusicFreeSourceRecord.sourceIDPrefix) {
            return String(localized: "MusicFree 音源")
        }
        return String(localized: "不可用的音源")
    }

    // MARK: - Editing

    @discardableResult
    func save(_ source: MusicSourceConfig, editingID: String? = nil) throws -> MusicSourceConfig {
        let normalized = try source.validated()

        if let editingID {
            guard let index = sources.firstIndex(where: { $0.id == editingID }) else {
            throw SourceValidationError.invalid(String(localized: "要编辑的音源已经不存在。"))
            }
            guard normalized.id == editingID else {
            throw SourceValidationError.invalid(
                String(localized: "编辑音源时不能修改 id。如需更换 id，请删除后重新添加。")
            )
            }
            sources[index] = normalized
        } else {
            guard !sources.contains(where: { $0.id == normalized.id }) else {
            throw SourceValidationError.invalid(
                String(localized: "音源 id「\(normalized.id)」已存在。如需修改，请编辑现有音源。")
            )
            }
            sources.append(normalized)
        }

        // Configuration changes can invalidate prior health/latency data.
        health = health.filter { !$0.key.hasPrefix(normalized.id + "|") }
        if let preferred = preferredMirrors[normalized.id],
           !normalized.mirrors.contains(where: { $0.baseURL == preferred && $0.enabled }) {
            preferredMirrors.removeValue(forKey: normalized.id)
        }
        persistSources()
        persistState()
        invalidatePlaybackCandidateCache()
        return normalized
    }

    func delete(_ sourceID: String) {
        delete(ids: [sourceID])
    }

    /// Removes all selected JSON sources, cleaning their health and preference
    /// state. The source list and state file are each written once.
    func delete<S: Sequence>(ids: S) where S.Element == String {
        let wanted = Set(ids)
        guard !wanted.isEmpty else { return }
        let removedIDs = sources.map(\.id).filter { wanted.contains($0) }
        guard !removedIDs.isEmpty else { return }
        sources.removeAll { wanted.contains($0.id) }
        for id in removedIDs {
            cleanupState(forSourceID: id)
        }
        persistSources()
        persistState()
        invalidatePlaybackCandidateCache()
    }

    func toggleEnabled(_ sourceID: String) {
        if disabledSourceIDs.contains(sourceID) {
            disabledSourceIDs.remove(sourceID)
        } else {
            disabledSourceIDs.insert(sourceID)
        }
        persistState()
        invalidatePlaybackCandidateCache()
    }

    /// Sets an explicit enabled state. Safe to call when the caller only knows
    /// the desired state, unlike `toggleEnabled`.
    func setEnabled(_ enabled: Bool, sourceID: String) {
        guard sources.contains(where: { $0.id == sourceID }) else { return }
        guard isEnabled(sourceID) != enabled else { return }
        toggleEnabled(sourceID)
    }

    func setBuiltinSourceEnabled(_ enabled: Bool) {
        guard demoSourceRemoved == enabled else { return }
        demoSourceRemoved = !enabled
        persistState()
        invalidatePlaybackCandidateCache()
    }

    func removeBuiltinSource() {
        setBuiltinSourceEnabled(false)
    }

    func restoreBuiltinSource() {
        setBuiltinSourceEnabled(true)
    }

    func moveSource(id: String, by offset: Int) {
        guard let index = sources.firstIndex(where: { $0.id == id }) else { return }
        let destination = index + offset
        guard sources.indices.contains(destination) else { return }
        sources.swapAt(index, destination)
        persistSources()
        invalidatePlaybackCandidateCache()
    }

    func setPreferredMirror(sourceID: String, baseURL: String) {
        guard let source = source(withID: sourceID),
              source.mirrors.contains(where: { $0.baseURL == baseURL && $0.enabled }) else { return }
        preferredMirrors[sourceID] = baseURL
        persistState()
    }

    func reset() {
        sources = []
        disabledSourceIDs = []
        preferredMirrors = [:]
        health = [:]
        autoRoute = true
        isTesting = false
        demoSourceRemoved = false
        DiskStore.remove("sources.json")
        DiskStore.remove("source-state.json")
        invalidatePlaybackCandidateCache()
    }

    private func cleanupState(forSourceID sourceID: String) {
        disabledSourceIDs.remove(sourceID)
        preferredMirrors.removeValue(forKey: sourceID)
        health = health.filter { !$0.key.hasPrefix(sourceID + "|") }
    }

    private func persistSources() {
        DiskStore.save(sources, to: "sources.json")
    }

    private func persistState() {
        let state = SourceState(
            autoRoute: autoRoute,
            preferredMirrors: preferredMirrors,
            disabledSourceIDs: Array(disabledSourceIDs).sorted(),
            demoSourceRemoved: demoSourceRemoved
        )
        DiskStore.save(state, to: "source-state.json")
    }

    // MARK: - Health and routing

    static func healthKey(_ sourceID: String, _ baseURL: String) -> String {
        "\(sourceID)|\(baseURL)"
    }

    func health(for sourceID: String, mirror: SourceMirror) -> MirrorHealth {
        health[SourceRegistry.healthKey(sourceID, mirror.baseURL)] ?? MirrorHealth()
    }

    private func recordSuccess(sourceID: String, baseURL: String, latencyMs: Int) {
        let key = SourceRegistry.healthKey(sourceID, baseURL)
        var value = health[key] ?? MirrorHealth()
        value.latencyMs = max(1, latencyMs)
        value.lastChecked = Date()
        value.lastSuccess = Date()
        value.lastError = nil
        value.consecutiveFailures = 0
        health[key] = value
    }

    private func recordFailure(sourceID: String, baseURL: String, message: String) {
        let key = SourceRegistry.healthKey(sourceID, baseURL)
        var value = health[key] ?? MirrorHealth()
        value.latencyMs = nil
        value.lastChecked = Date()
        value.lastError = message
        value.consecutiveFailures += 1
        health[key] = value
    }

    private func mirrorScore(sourceID: String, mirror: SourceMirror) -> Double {
        guard let value = health[SourceRegistry.healthKey(sourceID, mirror.baseURL)] else {
            return 500
        }
        switch value.status {
        case .unknown:
            return 500
        case .reachable:
            return Double(value.latencyMs ?? 300) + Double(value.consecutiveFailures) * 400
        case .unreachable:
            return 100_000 + Double(value.consecutiveFailures) * 1_000
        }
    }

    private func orderedMirrors(for source: MusicSourceConfig) -> [SourceMirror] {
        let available = source.mirrors.filter { $0.enabled }
        if autoRoute {
            return available.enumerated().sorted { lhs, rhs in
                let leftScore = mirrorScore(sourceID: source.id, mirror: lhs.element)
                let rightScore = mirrorScore(sourceID: source.id, mirror: rhs.element)
                if leftScore == rightScore { return lhs.offset < rhs.offset }
                return leftScore < rightScore
            }.map { $0.element }
        }

        if let preferred = preferredMirrors[source.id],
           let match = available.first(where: { $0.baseURL == preferred }) {
            return [match] + available.filter { $0.baseURL != preferred }
        }
        return available
    }

    /// Mirrors in the order they will actually be tried for a source, respecting
    /// automatic routing or the user's manually preferred line.
    func routedMirrors(for sourceID: String) -> [SourceMirror] {
        guard let source = source(withID: sourceID) else { return [] }
        return orderedMirrors(for: source)
    }

    var healthSummary: HealthSummary {
        let enabled = enabledSources
        var lineCount = 0
        var reachable = 0
        var latencies: [Int] = []
        for source in enabled {
            for mirror in source.mirrors where mirror.enabled {
                lineCount += 1
                let state = health(for: source.id, mirror: mirror)
                if state.status == .reachable {
                    reachable += 1
                    if let latency = state.latencyMs { latencies.append(latency) }
                }
            }
        }
        let average = latencies.isEmpty ? nil : latencies.reduce(0, +) / latencies.count
        return HealthSummary(
            sourceCount: enabled.count,
            lineCount: lineCount,
            reachableCount: reachable,
            averageLatencyMs: average
        )
    }

    /// Probes mirrors concurrently. With `force == false` recent checks are reused.
    func refreshHealth(force: Bool = false, sourceID: String? = nil) async {
        guard !isTesting else { return }

        let targetSources: [MusicSourceConfig]
        if let sourceID {
            targetSources = sources.filter { $0.id == sourceID }
        } else {
            targetSources = enabledSources
        }

        let requests = targetSources.flatMap { source in
            source.mirrors.filter { $0.enabled }.map { ProbeRequest(source: source, mirror: $0) }
        }
        guard !requests.isEmpty else { return }

        if !force {
            let freshWindow: TimeInterval = 90
            let now = Date()
            let allFresh = requests.allSatisfy { request in
                guard let value = health[SourceRegistry.healthKey(request.source.id, request.mirror.baseURL)],
                      let checked = value.lastChecked else { return false }
                return now.timeIntervalSince(checked) < freshWindow
            }
            if allFresh { return }
        }

        isTesting = true
        defer { isTesting = false }

        let outcomes = await withTaskGroup(of: ProbeOutcome.self, returning: [ProbeOutcome].self) { group in
            for request in requests {
                group.addTask {
                    await SourceRegistry.probe(source: request.source, mirror: request.mirror)
                }
            }
            var results: [ProbeOutcome] = []
            for await outcome in group {
                results.append(outcome)
            }
            return results
        }

        guard !Task.isCancelled else { return }
        for outcome in outcomes {
            if let error = outcome.errorMessage {
                recordFailure(sourceID: outcome.sourceID, baseURL: outcome.baseURL, message: error)
            } else if let latency = outcome.latencyMs {
                recordSuccess(sourceID: outcome.sourceID, baseURL: outcome.baseURL, latencyMs: latency)
            }
        }
    }

    private nonisolated static func probe(source: MusicSourceConfig, mirror: SourceMirror) async -> ProbeOutcome {
        let hasExplicitHealth = source.endpoints.health != nil
        let endpoint = source.endpoints.health.map {
            SourceEndpoints.FlatRequest(
                method: $0.method ?? "GET",
                path: $0.path,
                query: $0.query,
                headers: $0.headers,
                body: $0.body
            )
        } ?? SourceEndpoints.FlatRequest(method: "GET", path: "/", query: nil, headers: nil, body: nil)

        do {
            let request = try SourceRequestBuilder.makeRequest(
                source: source,
                mirror: mirror,
                endpoint: endpoint,
                variables: [:],
                timeout: 6
            )
            let started = Date()
            let (_, response) = try await URLSession.shared.data(for: request)
            let latency = max(1, Int(Date().timeIntervalSince(started) * 1000))
            guard let http = response as? HTTPURLResponse else {
            return ProbeOutcome(
                sourceID: source.id,
                baseURL: mirror.baseURL,
                latencyMs: nil,
                errorMessage: String(localized: "无效的响应")
            )
            }
            let upperBound = hasExplicitHealth ? 400 : 500
            if (200..<upperBound).contains(http.statusCode) {
                return ProbeOutcome(sourceID: source.id, baseURL: mirror.baseURL, latencyMs: latency, errorMessage: nil)
            }
            return ProbeOutcome(
                sourceID: source.id,
                baseURL: mirror.baseURL,
                latencyMs: nil,
                errorMessage: "HTTP \(http.statusCode)"
            )
        } catch {
            return ProbeOutcome(
                sourceID: source.id,
                baseURL: mirror.baseURL,
                latencyMs: nil,
                errorMessage: error.localizedDescription
            )
        }
    }

    // MARK: - Source health probe

    /// Runs a real search+resolve probe across up to three enabled mirrors in
    /// routed order and reports healthy if any of them works. It does not record
    /// mirror health or touch global search state, so a health check cannot
    /// alter normal routing.
    func probe(
        sourceID: String,
        query: String,
        timeout: TimeInterval = 25
    ) async -> SourceProbeOutcome {
        guard let source = source(withID: sourceID) else {
            return .unhealthy(String(localized: "音源不存在"))
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .unhealthy(String(localized: "检测关键词为空"))
        }
        let mirrors = Array(orderedMirrors(for: source).prefix(3))
        guard !mirrors.isEmpty else {
            return .unhealthy(String(localized: "「\(source.name)」没有启用任何线路"))
        }
        let qualities = source.qualities.sorted(by: <)
        guard !qualities.isEmpty else {
            return .unhealthy(String(localized: "音源未声明可用音质"))
        }
        let deadline = Date().addingTimeInterval(max(1, timeout))

        var sawTransient = false
        var lastMessage: String?

        for mirror in mirrors {
            if Task.isCancelled { return .cancelled }
            if Date() >= deadline {
                return .transientFailure(
                    lastMessage ?? String(localized: "音源检测超时")
                )
            }

            let batch = await searchOne(
                source: source,
                order: 0,
                query: trimmed,
                limit: 3,
                mirror: mirror,
                recordHealth: false
            )
            if Task.isCancelled { return .cancelled }
            if let message = batch.errorMessage {
                let outcome = SourceProbeHeuristics.outcome(forMessage: message)
                if outcome.status == .transientFailure { sawTransient = true }
                lastMessage = outcome.message
                continue
            }
            guard !batch.candidates.isEmpty else {
                lastMessage = String(localized: "搜索「\(trimmed)」没有返回结果")
                continue
            }

            for candidate in batch.candidates.prefix(2) {
                for quality in qualities {
                    if Task.isCancelled { return .cancelled }
                    if Date() >= deadline {
                        return .transientFailure(
                            lastMessage ?? String(localized: "音源检测超时")
                        )
                    }
                    do {
                        let resolved = try await resolveStream(
                            candidate: candidate,
                            source: source,
                            quality: quality,
                            mirror: mirror,
                            recordHealth: false
                        )
                        let validation = await PlaybackStreamValidator.shared.validate(
                            url: resolved.url,
                            headers: resolved.headers
                        )
                        if Task.isCancelled { return .cancelled }
                        guard validation.isPlayable else {
                            let outcome = SourceProbeHeuristics.outcome(
                                forMessage: validation.error.localizedDescription
                            )
                            if outcome.status == .transientFailure { sawTransient = true }
                            lastMessage = outcome.message
                            continue
                        }
                        return .healthy()
                    } catch is CancellationError {
                        return .cancelled
                    } catch {
                        if Task.isCancelled { return .cancelled }
                        let outcome = SourceProbeHeuristics.outcome(for: error)
                        if outcome.status == .cancelled { return .cancelled }
                        if outcome.status == .transientFailure { sawTransient = true }
                        lastMessage = outcome.message
                    }
                }
            }
        }

        if sawTransient {
            return .transientFailure(lastMessage)
        }
        return .unhealthy(
            lastMessage ?? String(localized: "搜索「\(trimmed)」返回的歌曲都无法播放")
        )
    }

    // MARK: - Search

    /// Searches all enabled online sources in parallel, then merges identical songs so
    /// playback can fall back across sources. Built-in demo results are appended last.
    func searchAll(
        query: String,
        limitPerSource: Int = 20,
        includeDemo: Bool = true
    ) async -> SearchOutcome {
        let started = Date()
        let trimmed = query.lxTrimmed
        guard !trimmed.isEmpty else {
            return SearchOutcome(tracks: [], failures: [], elapsed: 0, onlineSourceCount: onlineSourceCount)
        }

        let active = enabledSources
        // Run the three source families concurrently, and cap each family so a
        // dead mirror / uninitialized script cannot hold the whole search for
        // minutes. JSON sources are capped individually; LX and MusicFree have
        // one cap per family.
        let lxOutcomeTask = Task { @MainActor in
            await self.timedLXSearchAll(query: trimmed, limit: limitPerSource)
        }
        let musicFreeOutcomeTask = Task { @MainActor in
            await self.timedMusicFreeSearchAll(query: trimmed, limit: limitPerSource)
        }
        let batches = await withTaskGroup(of: SourceBatchOutcome.self, returning: [SourceBatchOutcome].self) { group in
            for (order, source) in active.enumerated() {
                group.addTask {
                    let outcome = await self.withSearchTimeout(10) {
                        await self.searchOne(
                            source: source,
                            order: order,
                            query: trimmed,
                            limit: limitPerSource
                        )
                    }
                    if let outcome {
                        return outcome
                    }
                    return SourceBatchOutcome(
                        sourceID: source.id,
                        sourceName: source.name,
                        order: order,
                        candidates: [],
                        errorMessage: String(localized: "搜索超时")
                    )
                }
            }
            var collected: [SourceBatchOutcome] = []
            for await batch in group {
                collected.append(batch)
            }
            return collected.sorted { $0.order < $1.order }
        }

        var tracks: [Track] = []
        var indexByKey: [String: Int] = [:]
        var failures: [SourceFailure] = []

        func merge(_ candidates: [TrackCandidate]) {
            for candidate in candidates {
                let identity = Track.identityKey(title: candidate.title, artist: candidate.artist)
                if let index = indexByKey[identity] {
                    tracks[index].merge(candidate: candidate)
                } else {
                    indexByKey[identity] = tracks.count
                    tracks.append(Track.from(candidate: candidate))
                }
            }
        }

        for batch in batches {
            if let message = batch.errorMessage {
                failures.append(SourceFailure(sourceID: batch.sourceID, sourceName: batch.sourceName, message: message))
            }
            merge(batch.candidates)
        }

        if let lxOutcome = await lxOutcomeTask.value {
            failures.append(contentsOf: lxOutcome.failures)
            merge(lxOutcome.candidates)
        } else if lxSources != nil {
            failures.append(
                SourceFailure(
                    sourceID: "lx-timeout",
                    sourceName: String(localized: "洛雪 JS 音源"),
                    message: String(localized: "洛雪 JS 音源搜索超时")
                )
            )
        }

        if let musicFreeOutcome = await musicFreeOutcomeTask.value {
            failures.append(contentsOf: musicFreeOutcome.failures)
            merge(musicFreeOutcome.candidates)
        } else if musicFreeSources != nil {
            failures.append(
                SourceFailure(
                    sourceID: "musicfree-timeout",
                    sourceName: String(localized: "MusicFree 音源"),
                    message: String(localized: "MusicFree 音源搜索超时")
                )
            )
        }

        if includeDemo, isBuiltinSourceEnabled {
            let demoResults = DemoLibrary.shared.search(query: trimmed, limit: limitPerSource)
            for demo in demoResults where indexByKey[demo.identityKey] == nil {
                tracks.append(demo)
            }
        }

        return SearchOutcome(
            tracks: tracks,
            failures: failures,
            elapsed: Date().timeIntervalSince(started),
            onlineSourceCount: onlineSourceCount
        )
    }

    /// Runs an operation with a hard timeout, returning nil when the deadline
    /// wins. The timed-out child task is cancelled; callers treat nil as a
    /// non-fatal failure so other sources can still contribute results.
    private func withSearchTimeout<T: Sendable>(
        _ seconds: TimeInterval,
        _ operation: @escaping @Sendable () async -> T
    ) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await operation() }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(max(0.1, seconds) * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private func timedLXSearchAll(
        query: String,
        limit: Int
    ) async -> LXSourceSearchOutcome? {
        guard let lxSources else { return nil }
        return await withSearchTimeout(12) {
            await lxSources.searchAll(query: query, limit: limit)
        }
    }

    private func timedMusicFreeSearchAll(
        query: String,
        limit: Int
    ) async -> MusicFreeSearchOutcome? {
        guard let musicFreeSources else { return nil }
        return await withSearchTimeout(12) {
            await musicFreeSources.searchAll(query: query, limit: limit)
        }
    }

    private func searchOne(
        source: MusicSourceConfig,
        order: Int,
        query: String,
        limit: Int,
        mirror: SourceMirror? = nil,
        recordHealth: Bool = true
    ) async -> SourceBatchOutcome {
        let variables = [
            "query": query,
            "limit": "\(max(1, limit))",
            "page": "1"
        ]
        do {
            let payload = try await fetchPayload(
                source: source,
                kind: .search,
                variables: variables,
                timeout: 20,
                requiresJSON: true,
                mirror: mirror,
                recordHealth: recordHealth
            )
            guard let json = payload.json else { throw SourceClientError.invalidJSON }
            let itemsPath = source.endpoints.search.itemsPath
            guard let rawItems = JSONTraversal.value(at: itemsPath, in: json) else {
                throw SourceClientError.missingItems(itemsPath)
            }
            guard let items = rawItems as? [Any] else {
            throw SourceClientError.invalidPayload(
                String(localized: "search.itemsPath「\(itemsPath)」指向的不是数组。")
            )
            }

            let mirrorBaseURL = URL(string: payload.mirror.baseURL)
            var candidates: [TrackCandidate] = []
            var seenIDs: Set<String> = []
            for item in items {
                guard candidates.count < max(1, limit) else { break }
                guard let candidate = SourceRegistry.candidate(
                    from: item,
                    source: source,
                    baseURL: mirrorBaseURL
                ) else { continue }
                guard seenIDs.insert(candidate.remoteID).inserted else { continue }
                candidates.append(candidate)
            }
            if !items.isEmpty && candidates.isEmpty {
            throw SourceClientError.invalidPayload(
                String(localized: "接口返回了歌曲，但字段映射没有匹配到任何一首，请检查 search.fields。")
            )
            }
            return SourceBatchOutcome(
                sourceID: source.id,
                sourceName: source.name,
                order: order,
                candidates: candidates,
                errorMessage: nil
            )
        } catch is CancellationError {
            return SourceBatchOutcome(
                sourceID: source.id, sourceName: source.name, order: order, candidates: [], errorMessage: nil
            )
        } catch {
            if Task.isCancelled {
                return SourceBatchOutcome(
                    sourceID: source.id, sourceName: source.name, order: order, candidates: [], errorMessage: nil
                )
            }
            return SourceBatchOutcome(
                sourceID: source.id,
                sourceName: source.name,
                order: order,
                candidates: [],
                errorMessage: error.localizedDescription
            )
        }
    }

    private nonisolated static func candidate(
        from item: Any,
        source: MusicSourceConfig,
        baseURL: URL?
    ) -> TrackCandidate? {
        let fields = source.endpoints.search.fields
        guard let remoteID = JSONTraversal.string(JSONTraversal.value(at: fields.id, in: item))?.lxTrimmed,
              !remoteID.isEmpty,
              let title = JSONTraversal.string(JSONTraversal.value(at: fields.title, in: item))?.lxTrimmed,
              !title.isEmpty else {
            return nil
        }

        let artist = JSONTraversal.string(fields.artist.isEmpty ? nil : JSONTraversal.value(at: fields.artist, in: item))?
            .lxTrimmed
        let album = fields.album.flatMap { JSONTraversal.string(JSONTraversal.value(at: $0, in: item)) }?
            .lxTrimmed

        var duration: TimeInterval?
        if let durationPath = fields.duration,
           let rawDuration = JSONTraversal.double(JSONTraversal.value(at: durationPath, in: item)) {
            let value = fields.durationUnit == .milliseconds ? rawDuration / 1000 : rawDuration
            if value.isFinite && value > 0 { duration = value }
        }

        var coverURL: String?
        if let coverPath = fields.cover,
           let rawCover = JSONTraversal.string(JSONTraversal.value(at: coverPath, in: item))?.lxTrimmed,
           !rawCover.isEmpty {
            if rawCover.hasPrefix("//") {
                coverURL = "https:" + rawCover
            } else if let url = SourceRequestBuilder.resolveURL(rawCover, against: baseURL ?? URL(string: "https://localhost")!),
                      let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                coverURL = url.absoluteString
            }
        }

        return TrackCandidate(
            sourceID: source.id,
            remoteID: remoteID,
            title: title,
            artist: artist?.isEmpty == false
                ? artist!
                : String(localized: "未知艺人"),
            album: album ?? "",
            duration: duration,
            coverURL: coverURL,
            qualities: source.qualities
        )
    }

    // MARK: - Playback candidates

    /// True when the platform can be played by at least one enabled source:
    /// an LX adapter for the platform, an enabled JSON source with an enabled
    /// line, or a ready MusicFree plugin that declares the matching platform.
    /// JSON sources are not tied to a platform, so any usable JSON source
    /// counts for every platform; playback then searches it for the song.
    func canPlayPlatform(_ platform: LXPlatform) -> Bool {
        if let lxSources, !lxSources.qualities(for: platform).isEmpty {
            return true
        }
        if enabledSources.contains(where: { source in
            source.mirrors.contains(where: { $0.enabled })
        }) {
            return true
        }
        guard let musicFreeSources else { return false }
        return musicFreeSources.items.contains { item in
            musicFreeSources.isAvailable(scriptID: item.id)
                && SourceRegistry.musicFreePluginCanPlay(platform: platform, item: item)
        }
    }

    /// Ordered candidates for playback. Remote tracks with a known platform
    /// (official chart tracks, or tracks whose LX script failed at musicUrl
    /// time) lazily search enabled JSON sources and matching MusicFree plugins
    /// for the same song, even when an LX adapter is available. Synthesized
    /// matches follow the global source order (JSON, then LX, then MusicFree);
    /// direct-ID JSON fallbacks are appended last. Results are cached per
    /// track and source signature, so repeated playback and the source picker
    /// never repeat the searches. If synthesis adds nothing new, the existing
    /// candidate order is returned unchanged.
    func playbackCandidates(for track: Track) async -> [TrackCandidate] {
        let signature = homeSourceSignature
        preparePlaybackCandidateCache(signature: signature)
        if let cached = playbackCandidateCache[track.id], cached.signature == signature {
            return cached.candidates
        }

        let existing = orderedCandidates(for: track)
        guard shouldSynthesizePlaybackCandidates(for: track) else {
            return existing
        }

        let synthesized = await synthesizePlaybackCandidates(for: track)
        guard !Task.isCancelled else { return existing }

        // If every synthesized candidate is already on the track, keep the
        // existing order. Cache the no-op result so the searches are not
        // repeated until the source signature changes.
        let existingIDs = Set(existing.map(\.id))
        let synthesizedIDs = Set(
            (synthesized.matchedJSON + synthesized.musicFree + synthesized.directIDJSON)
                .map(\.id)
        )
        if synthesizedIDs.subtracting(existingIDs).isEmpty {
            playbackCandidateCache[track.id] = PlaybackCandidateCacheEntry(
                signature: signature,
                candidates: existing,
                storedAt: Date()
            )
            trimPlaybackCandidateCache()
            return existing
        }

        let merged = mergePlaybackCandidates(existing: existing, synthesized: synthesized)
        playbackCandidateCache[track.id] = PlaybackCandidateCacheEntry(
            signature: signature,
            candidates: merged,
            storedAt: Date()
        )
        trimPlaybackCandidateCache()
        if merged == existing {
            return existing
        }
        return merged
    }

    /// Cache-only variant used after `resolveRemote` to enrich the source menu.
    /// It never starts a network search; on a cache miss it returns the
    /// existing ordered candidates.
    func cachedPlaybackCandidates(for track: Track) -> [TrackCandidate] {
        let signature = homeSourceSignature
        if let cached = playbackCandidateCache[track.id], cached.signature == signature {
            return cached.candidates
        }
        return orderedCandidates(for: track)
    }

    private struct SynthesizedPlaybackCandidates {
        let matchedJSON: [TrackCandidate]
        let directIDJSON: [TrackCandidate]
        let musicFree: [TrackCandidate]
    }

    /// Remote tracks with a known platform always get a synthesis pass. An
    /// enabled LX adapter is not a reason to skip: its script may fail at
    /// musicUrl time while JSON or a MusicFree plugin can still resolve the
    /// song. Tracks without an LX payload or `lx-` source ID are left alone.
    private func shouldSynthesizePlaybackCandidates(for track: Track) -> Bool {
        guard track.kind == .remote else { return false }
        return playbackPlatform(for: track) != nil
    }

    private func playbackPlatform(for track: Track) -> LXPlatform? {
        track.lx?.platform ?? track.sourceID.flatMap(LXPlatform.fromSourceID)
    }

    private func synthesizePlaybackCandidates(
        for track: Track
    ) async -> SynthesizedPlaybackCandidates {
        guard let platform = playbackPlatform(for: track) else {
            return SynthesizedPlaybackCandidates(
                matchedJSON: [],
                directIDJSON: [],
                musicFree: []
            )
        }

        let existingSourceIDs = Set(track.allCandidates.map(\.sourceID))
        let existingMusicFreeIDs = Set(
            track.allCandidates.compactMap { $0.musicFree?.scriptID }
        )
        let songID = track.lx?.songID ?? track.remoteID

        // JSON first: search each enabled source that is not already on the
        // track. Sources are searched concurrently, then kept in source order.
        let jsonSources = enabledSources.filter { source in
            !existingSourceIDs.contains(source.id)
                && source.mirrors.contains(where: { $0.enabled })
        }
        let query = "\(track.title) \(track.artist)".lxTrimmed
        var matchedJSON: [TrackCandidate] = []
        var directIDJSON: [TrackCandidate] = []

        if !jsonSources.isEmpty {
            if query.isEmpty {
                if let songID, !songID.isEmpty {
                    directIDJSON = jsonSources.map {
                        SourceRegistry.directIDCandidate(source: $0, songID: songID, track: track)
                    }
                }
            } else {
                let batches = await withTaskGroup(
                    of: SourceBatchOutcome.self,
                    returning: [SourceBatchOutcome].self
                ) { group in
                    for (order, source) in jsonSources.enumerated() {
                        group.addTask {
                            let outcome = await self.withSearchTimeout(10) {
                                await self.searchOne(
                                    source: source,
                                    order: order,
                                    query: query,
                                    limit: 5
                                )
                            }
                            if let outcome {
                                return outcome
                            }
                            return SourceBatchOutcome(
                                sourceID: source.id,
                                sourceName: source.name,
                                order: order,
                                candidates: [],
                                errorMessage: String(localized: "搜索超时")
                            )
                        }
                    }
                    var collected: [SourceBatchOutcome] = []
                    for await batch in group {
                        collected.append(batch)
                    }
                    return collected.sorted { $0.order < $1.order }
                }

                for batch in batches {
                    guard jsonSources.indices.contains(batch.order) else { continue }
                    let source = jsonSources[batch.order]
                    if let match = SourceRegistry.bestMatch(for: track, in: batch.candidates) {
                        matchedJSON.append(match)
                    } else if let songID, !songID.isEmpty {
                        // Last resort: a proxy JSON source may accept the
                        // platform's song id directly even when its search
                        // endpoint cannot find or match the song.
                        directIDJSON.append(
                            SourceRegistry.directIDCandidate(
                                source: source,
                                songID: songID,
                                track: track
                            )
                        )
                    }
                }
            }
        }

        // MusicFree: only ready plugins that map to the track's platform.
        var musicFreeCandidates: [TrackCandidate] = []
        if let musicFreeSources, let songID, !songID.isEmpty {
            for item in musicFreeSources.items {
                guard !existingMusicFreeIDs.contains(item.id) else { continue }
                guard musicFreeSources.isAvailable(scriptID: item.id) else { continue }
                guard SourceRegistry.musicFreePluginMatches(platform: platform, item: item) else {
                    continue
                }
                guard SourceRegistry.canSynthesizeMusicFreeCandidate(
                    platform: platform,
                    track: track,
                    item: item
                ) else {
                    continue
                }

                let qualityKeys: [String]
                if platform == .qs {
                    qualityKeys = SodaNative.supportedQualityKeys
                } else if !item.record.qualitys.isEmpty {
                    qualityKeys = item.record.qualitys
                } else {
                    qualityKeys = SodaNative.supportedQualityKeys
                }

                var payloadItem: [String: Any] = [
                    "id": songID,
                    "title": track.title,
                    "artist": track.artist,
                    "platform": item.record.metadata.platform,
                    "qualities": qualityKeys
                ]
                if !track.album.isEmpty { payloadItem["album"] = track.album }
                if let coverURL = track.coverURL, !coverURL.isEmpty {
                    payloadItem["artwork"] = coverURL
                }
                if let duration = track.duration, duration.isFinite, duration > 0 {
                    payloadItem["duration"] = duration
                }
                // Keep plugin-specific fields from the official-chart
                // musicInfo while overriding the standard item keys above.
                if let lx = track.lx,
                   let data = lx.musicInfoJSON.data(using: .utf8),
                   let info = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                    var merged = info
                    for (key, value) in payloadItem {
                        merged[key] = value
                    }
                    payloadItem = merged
                }
                guard JSONSerialization.isValidJSONObject(payloadItem),
                      let data = try? JSONSerialization.data(
                          withJSONObject: payloadItem,
                          options: [.sortedKeys]
                      ),
                      let itemJSON = String(data: data, encoding: .utf8) else {
                    continue
                }

                let payload = MusicFreeTrackPayload(scriptID: item.id, itemJSON: itemJSON)
                let advertised = musicFreeSources.qualities(for: payload)
                let fallback = MusicFreeQualityMapper.audioQualities(for: qualityKeys)
                musicFreeCandidates.append(
                    TrackCandidate(
                        sourceID: item.record.registrySourceID,
                        remoteID: songID,
                        title: track.title,
                        artist: track.artist,
                        album: track.album,
                        duration: track.duration,
                        coverURL: track.coverURL,
                        qualities: advertised.isEmpty ? fallback : advertised,
                        musicFree: payload
                    )
                )
            }
        }

        return SynthesizedPlaybackCandidates(
            matchedJSON: matchedJSON,
            directIDJSON: directIDJSON,
            musicFree: musicFreeCandidates
        )
    }

    private func mergePlaybackCandidates(
        existing: [TrackCandidate],
        synthesized: SynthesizedPlaybackCandidates
    ) -> [TrackCandidate] {
        let jsonPriority = Dictionary(uniqueKeysWithValues: sources.enumerated().map { index, source in
            (source.id, index)
        })
        let lxPlatforms = lxSources?.availablePlatforms ?? []
        let lxPriority = Dictionary(uniqueKeysWithValues: lxPlatforms.enumerated().map { index, platform in
            (platform.sourceID, sources.count + index)
        })
        let musicFreeBase = sources.count + lxPlatforms.count
        let musicFreePriority = Dictionary(
            uniqueKeysWithValues: (musicFreeSources?.orderedScriptIDs ?? []).enumerated().map { index, scriptID in
                (scriptID, musicFreeBase + index)
            }
        )

        func priority(_ candidate: TrackCandidate) -> Int {
            candidatePriority(
                candidate,
                jsonPriority: jsonPriority,
                lxPriority: lxPriority,
                musicFreePriority: musicFreePriority
            ) ?? Int.max
        }

        let regular = (existing + synthesized.matchedJSON + synthesized.musicFree)
            .filter { priority($0) != Int.max }
        let sorted = regular.enumerated().sorted { lhs, rhs in
            let left = priority(lhs.element)
            let right = priority(rhs.element)
            if left == right { return lhs.offset < rhs.offset }
            return left < right
        }.map(\.element)

        var result: [TrackCandidate] = []
        var seen: Set<String> = []
        for candidate in sorted where seen.insert(candidate.id).inserted {
            result.append(candidate)
        }
        // Direct-ID JSON candidates are a last resort and stay after every
        // candidate that was actually matched or already on the track.
        for candidate in synthesized.directIDJSON
        where priority(candidate) != Int.max && seen.insert(candidate.id).inserted {
            result.append(candidate)
        }
        return result
    }

    private func preparePlaybackCandidateCache(signature: String) {
        guard playbackCandidateCacheSignature != signature else { return }
        playbackCandidateCache.removeAll()
        playbackCandidateCacheSignature = signature
    }

    private func invalidatePlaybackCandidateCache() {
        playbackCandidateCache.removeAll()
        playbackCandidateCacheSignature = nil
    }

    private func trimPlaybackCandidateCache() {
        while playbackCandidateCache.count > Self.playbackCandidateCacheLimit {
            guard let oldest = playbackCandidateCache.min(by: {
                $0.value.storedAt < $1.value.storedAt
            }) else {
                break
            }
            playbackCandidateCache.removeValue(forKey: oldest.key)
        }
    }

    private static func directIDCandidate(
        source: MusicSourceConfig,
        songID: String,
        track: Track
    ) -> TrackCandidate {
        TrackCandidate(
            sourceID: source.id,
            remoteID: songID,
            title: track.title,
            artist: track.artist,
            album: track.album,
            duration: track.duration,
            coverURL: track.coverURL,
            qualities: source.qualities
        )
    }

    // MARK: - Cross-source track matching

    /// Picks the best search result for a track. A folded identity match wins;
    /// otherwise a title match (equality or containment) is required and the
    /// artist overlap breaks ties. Candidates are returned in result order, so
    /// equal scores keep the search engine's relevance order.
    private static func bestMatch(
        for track: Track,
        in candidates: [TrackCandidate]
    ) -> TrackCandidate? {
        let trackIdentity = track.identityKey
        // An exact folded identity always wins over any fuzzy match.
        if let exact = candidates.first(where: {
            Track.identityKey(title: $0.title, artist: $0.artist) == trackIdentity
        }) {
            return exact
        }

        var best: (candidate: TrackCandidate, score: Int)?
        for candidate in candidates {
            guard let score = matchScore(for: track, candidate: candidate) else { continue }
            if best == nil || score > best!.score {
                best = (candidate, score)
            }
        }
        return best?.candidate
    }

    private static func matchScore(
        for track: Track,
        candidate: TrackCandidate
    ) -> Int? {
        let trackTitles = titleVariants(for: track.title, artist: track.artist)
        let candidateTitles = titleVariants(for: candidate.title, artist: candidate.artist)
        var bestTitleScore: Int?
        for left in trackTitles {
            for right in candidateTitles {
                guard let score = SourceRegistry.titleScore(left, right) else { continue }
                if bestTitleScore == nil || score > bestTitleScore! {
                    bestTitleScore = score
                }
            }
        }
        guard let bestTitleScore else { return nil }

        let trackArtist = normalizedArtist(track.artist)
        let candidateArtist = normalizedArtist(candidate.artist)
        let artistScore: Int
        if trackArtist.isEmpty || candidateArtist.isEmpty {
            artistScore = 0
        } else if trackArtist == candidateArtist {
            artistScore = 40
        } else if trackArtist.contains(candidateArtist) || candidateArtist.contains(trackArtist) {
            artistScore = 25
        } else {
            let overlap = artistOverlap(trackArtist, candidateArtist)
            artistScore = overlap > 0 ? min(20, overlap * 10) : 0
        }

        // A partial title match without any artist evidence is too risky.
        if bestTitleScore < 100, artistScore == 0,
           !trackArtist.isEmpty, !candidateArtist.isEmpty {
            return nil
        }
        return bestTitleScore + artistScore
    }

    /// Folded title with bracketed edition notes removed, plus a variant with
    /// the track's own artist stripped (some sources append it to the title).
    private static func titleVariants(for title: String, artist: String) -> [String] {
        let folded = title.lxFolded
        let stripped = stripBracketed(folded)
        var variants: [String] = []
        if !stripped.isEmpty { variants.append(stripped) }
        let artistFolded = artist.lxFolded
        if artistFolded.count >= 2 {
            let withoutArtist = stripped.replacingOccurrences(of: artistFolded, with: "")
            if !withoutArtist.isEmpty, withoutArtist != stripped {
                variants.append(withoutArtist)
            }
        }
        if variants.isEmpty, !folded.isEmpty {
            variants.append(folded)
        }
        return variants
    }

    private static func stripBracketed(_ value: String) -> String {
        let pattern = "[（(\\[【][^）)\\]】]*[）)\\]】]"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return value }
        let range = NSRange(value.startIndex..., in: value)
        return regex.stringByReplacingMatches(
            in: value,
            options: [],
            range: range,
            withTemplate: ""
        )
    }

    private static func titleScore(_ lhs: String, _ rhs: String) -> Int? {
        guard !lhs.isEmpty, !rhs.isEmpty else { return nil }
        if lhs == rhs { return 100 }
        let shorter = min(lhs.count, rhs.count)
        let longer = max(lhs.count, rhs.count)
        guard shorter >= 2, longer > 0 else { return nil }
        let ratio = Double(shorter) / Double(longer)
        // A title that is exactly half the longer one is usually a different
        // song ("晴天" vs "晴天娃娃"); require a strict majority overlap.
        guard ratio > 0.5 else { return nil }
        guard lhs.contains(rhs) || rhs.contains(lhs) else { return nil }
        return 50 + Int(30.0 * ratio)
    }

    private static func normalizedArtist(_ raw: String) -> String {
        let folded = raw.lxFolded
        let unknown = String(localized: "未知艺人").lxFolded
        return folded == unknown ? "" : folded
    }

    private static func artistOverlap(_ lhs: String, _ rhs: String) -> Int {
        let left = artistTokens(lhs)
        let right = artistTokens(rhs)
        guard !left.isEmpty, !right.isEmpty else { return 0 }
        var overlap = 0
        for leftToken in left {
            for rightToken in right {
                if leftToken == rightToken
                    || (leftToken.count >= 2
                        && rightToken.count >= 2
                        && (leftToken.contains(rightToken) || rightToken.contains(leftToken))) {
                    overlap += 1
                    break
                }
            }
        }
        return overlap
    }

    private static func artistTokens(_ value: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",，、/&;；|")
        let tokens = value
            .components(separatedBy: separators)
            .map { $0.lxTrimmed }
            .filter { !$0.isEmpty }
        return tokens.isEmpty && !value.isEmpty ? [value] : tokens
    }

    // MARK: - MusicFree platform matching

    private static func musicFreePluginMatches(
        platform: LXPlatform,
        item: MusicFreeSourceItem
    ) -> Bool {
        if platform == .qs {
            // Keep this in sync with the native Soda fallback eligibility.
            return SodaNative.isEligible(item.record)
        }
        let record = item.record
        return pluginPlatformMatches(platform, raw: record.metadata.platform)
            || pluginPlatformMatches(platform, raw: record.metadata.name)
    }

    /// Platform-level playability for the chart message and LX availability.
    /// It matches what synthesis can do for a fresh chart track: qishui uses
    /// the native Soda fallback; other platforms need a well-known alias so a
    /// bare item id is a reasonable bet.
    private static func musicFreePluginCanPlay(
        platform: LXPlatform,
        item: MusicFreeSourceItem
    ) -> Bool {
        guard musicFreePluginCanResolve(platform: platform, item: item) else { return false }
        if platform == .qs {
            return SodaNative.isEligible(item.record)
        }
        return pluginPlatformIsExactAlias(platform, raw: item.record.metadata.platform)
            || pluginPlatformIsExactAlias(platform, raw: item.record.metadata.name)
    }

    /// For non-qishui platforms we can only prove that a bare item id is
    /// enough when the plugin's own platform key is a well-known alias, or
    /// when the track already carries a MusicFree payload.
    private static func canSynthesizeMusicFreeCandidate(
        platform: LXPlatform,
        track: Track,
        item: MusicFreeSourceItem
    ) -> Bool {
        guard musicFreePluginCanResolve(platform: platform, item: item) else { return false }
        if platform == .qs {
            // The native Soda fallback resolves from the item id alone.
            return true
        }
        if track.allCandidates.contains(where: { $0.musicFree != nil }) {
            return true
        }
        let songID = track.lx?.songID ?? track.remoteID ?? ""
        guard !songID.isEmpty else { return false }
        return pluginPlatformIsExactAlias(platform, raw: item.record.metadata.platform)
            || pluginPlatformIsExactAlias(platform, raw: item.record.metadata.name)
    }

    /// Non-qishui plugins need a `getMediaSource` implementation. The manager
    /// defaults an empty method list to that name; qishui also has the native
    /// Soda fallback.
    private static func musicFreePluginCanResolve(
        platform: LXPlatform,
        item: MusicFreeSourceItem
    ) -> Bool {
        if platform == .qs { return true }
        let methods = item.record.methodNames
        return methods.isEmpty || methods.contains("getMediaSource")
    }

    private static func normalizedPlatformKey(_ raw: String) -> String {
        let folded = raw.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        ).lowercased()
        return folded.components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
    }

    private static func pluginPlatformMatches(
        _ platform: LXPlatform,
        raw: String
    ) -> Bool {
        let value = normalizedPlatformKey(raw)
        guard !value.isEmpty else { return false }
        switch platform {
        case .qs:
            return value == "qs"
                || value.contains("qishui")
                || value.contains("soda")
                || value.contains("汽水")
        case .kw:
            return value == "kw" || value.contains("kuwo") || value.contains("酷我")
        case .kg:
            return value == "kg" || value.contains("kugou") || value.contains("酷狗")
        case .tx:
            return value == "tx"
                || value == "qq"
                || value.contains("qqmusic")
                || value.contains("qq音乐")
                || value.contains("腾讯")
                || value.contains("tencent")
        case .wy:
            return value == "wy"
                || value == "163"
                || value.contains("netease")
                || value.contains("cloudmusic")
                || value.contains("网易")
        case .mg:
            return value == "mg" || value.contains("migu") || value.contains("咪咕")
        }
    }

    private static func pluginPlatformIsExactAlias(
        _ platform: LXPlatform,
        raw: String
    ) -> Bool {
        let value = normalizedPlatformKey(raw)
        guard !value.isEmpty else { return false }
        switch platform {
        case .qs:
            return ["qs", "qishui", "qishuimusic", "soda", "汽水", "汽水音乐"].contains(value)
        case .kw:
            return ["kw", "kwmusic", "kuwo", "kuwomusic", "酷我", "酷我音乐"].contains(value)
        case .kg:
            return ["kg", "kgmusic", "kugou", "kugoumusic", "酷狗", "酷狗音乐"].contains(value)
        case .tx:
            return ["tx", "qq", "qqmusic", "qq音乐", "腾讯", "腾讯音乐", "tencent"].contains(value)
        case .wy:
            return [
                "wy", "163", "netease", "neteasemusic", "cloudmusic",
                "网易", "网易云", "网易云音乐"
            ].contains(value)
        case .mg:
            return ["mg", "migu", "migumusic", "咪咕", "咪咕音乐"].contains(value)
        }
    }

    // MARK: - Stream resolution

    /// Tries the preferred quality across candidates in source-priority order, then
    /// falls back to lower qualities/sources until one playback URL resolves.
    func resolveRemote(
        track: Track,
        preferredQuality: AudioQuality,
        allowSynthesis: Bool = true
    ) async throws -> ResolvedPlayback {
        let candidates = allowSynthesis
            ? await playbackCandidates(for: track)
            : orderedCandidates(for: track)
        try Task.checkCancellation()
        guard !candidates.isEmpty else {
            throw SourceClientError.invalidPayload(
                String(localized: "《\(track.title)》没有可用的音源，请先在「音源」中导入或启用 JSON / 洛雪 JS / MusicFree 音源。")
            )
        }

        var lastError: Error?
        var attempts = 0

        func attempt(_ candidate: TrackCandidate, _ quality: AudioQuality) async throws -> ResolvedPlayback? {
            attempts += 1
            do {
                if let payload = candidate.lx {
                    guard let lxSources else {
            throw SourceClientError.invalidPayload(
                String(localized: "洛雪 JS 音源管理器不可用。")
            )
                    }
                    return try await lxSources.resolve(lx: payload, quality: quality)
                }
                if let payload = candidate.musicFree {
                    guard let musicFreeSources else {
                        throw SourceClientError.invalidPayload(
                            String(localized: "MusicFree 音源管理器不可用。")
                        )
                    }
                    return try await musicFreeSources.resolve(payload: payload, quality: quality)
                }
                guard let source = source(withID: candidate.sourceID),
                      isEnabled(source.id) else {
                    return nil
                }
                let resolved = try await resolveStream(
                    candidate: candidate,
                    source: source,
                    quality: quality
                )
                let validation = await PlaybackStreamValidator.shared.validate(
                    url: resolved.url,
                    headers: resolved.headers
                )
                try Task.checkCancellation()
                guard validation.isPlayable else {
                    throw validation.error
                }
                return resolved
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                lastError = error
                return nil
            }
        }

        // 1. Preferred quality, 2. lower qualities, 3. higher-only sources last.
        let preferredSequence = [preferredQuality] + AudioQuality.allCases
            .filter { $0 < preferredQuality }
            .sorted(by: >)

        for quality in preferredSequence {
            for candidate in candidates {
                let qualities = candidateQualities(candidate)
                guard qualities.contains(quality) else { continue }
                if let resolved = try await attempt(candidate, quality) {
                    return resolved
                }
            }
        }

        for candidate in candidates {
            let qualities = candidateQualities(candidate)
            let higher = qualities.filter { $0 > preferredQuality }.sorted(by: <)
            guard !higher.isEmpty else { continue }
            // These sources don't offer the preferred/lower qualities at all.
            let alreadyTried = preferredSequence.contains { qualities.contains($0) }
            guard !alreadyTried else { continue }
            for quality in higher {
                if let resolved = try await attempt(candidate, quality) {
                    return resolved
                }
            }
        }

        if let lastError {
            throw SourceClientError.invalidPayload(
                String(
                    localized: "无法播放《\(track.title)》：\(lastError.localizedDescription)\(lxPlaybackHint(for: candidates))"
                )
            )
        }
        if attempts == 0 {
            throw SourceClientError.invalidPayload(
                String(localized: "《\(track.title)》没有可用的音源。\(lxPlaybackHint(for: candidates))")
            )
        }
            throw SourceClientError.invalidPayload(
                String(localized: "无法播放《\(track.title)》。\(lxPlaybackHint(for: candidates))")
            )
    }

    /// Builds an error hint from the candidates that were actually tried.
    /// Synthesized JSON/MusicFree candidates are not stored on the track, so
    /// looking only at `track.allCandidates` would wrongly blame LX for a
    /// chart track that fell back to JSON or a MusicFree plugin.
    private func lxPlaybackHint(for candidates: [TrackCandidate]) -> String {
        let hasLX = candidates.contains { $0.lx != nil }
        let hasMusicFree = candidates.contains { $0.musicFree != nil }
        let hasJSON = candidates.contains { $0.lx == nil && $0.musicFree == nil }

        if hasLX, !hasJSON, !hasMusicFree {
            return String(
                localized: "（该曲目使用了洛雪 JS 音源；若脚本搜索正常但无法播放，通常是脚本自己的远程解析服务不可用）"
            )
        }
        if hasMusicFree, !hasLX, !hasJSON {
            return String(
                localized: "（该曲目使用了 MusicFree JS 音源；若搜索正常但无法播放，通常是插件自身的解析接口不可用或需要登录凭据）"
            )
        }
        if hasJSON, !hasLX, !hasMusicFree {
            // JSON sources already report their own concrete failures.
            return ""
        }
        guard hasLX || hasJSON || hasMusicFree else { return "" }

        var labels: [String] = []
        if hasJSON { labels.append("JSON") }
        if hasLX { labels.append("洛雪 JS") }
        if hasMusicFree { labels.append("MusicFree") }
        return String(
            localized: "（已尝试 \(labels.joined(separator: " / ")) 等多个音源；若搜索正常但无法播放，通常是音源自身的解析接口不可用）"
        )
    }

    private func orderedCandidates(for track: Track) -> [TrackCandidate] {
        let jsonPriority = Dictionary(uniqueKeysWithValues: sources.enumerated().map { index, source in
            (source.id, index)
        })
        let lxPlatforms = lxSources?.availablePlatforms ?? []
        let lxPriority = Dictionary(uniqueKeysWithValues: lxPlatforms.enumerated().map { index, platform in
            (platform.sourceID, sources.count + index)
        })
        let musicFreeBase = sources.count + lxPlatforms.count
        let musicFreePriority = Dictionary(uniqueKeysWithValues: (musicFreeSources?.orderedScriptIDs ?? []).enumerated().map { index, scriptID in
            (scriptID, musicFreeBase + index)
        })
        let active = track.allCandidates.enumerated().filter { _, candidate in
            candidatePriority(
                candidate,
                jsonPriority: jsonPriority,
                lxPriority: lxPriority,
                musicFreePriority: musicFreePriority
            ) != nil
        }
        return active.sorted { lhs, rhs in
            let left = candidatePriority(
                lhs.element,
                jsonPriority: jsonPriority,
                lxPriority: lxPriority,
                musicFreePriority: musicFreePriority
            ) ?? Int.max
            let right = candidatePriority(
                rhs.element,
                jsonPriority: jsonPriority,
                lxPriority: lxPriority,
                musicFreePriority: musicFreePriority
            ) ?? Int.max
            if left == right { return lhs.offset < rhs.offset }
            return left < right
        }.map { $0.element }
    }

    private func candidatePriority(
        _ candidate: TrackCandidate,
        jsonPriority: [String: Int],
        lxPriority: [String: Int],
        musicFreePriority: [UUID: Int]
    ) -> Int? {
        if let payload = candidate.lx {
            guard let lxSources, !lxSources.qualities(for: payload.platform).isEmpty else { return nil }
            return lxPriority[payload.platform.sourceID]
        }
        if let payload = candidate.musicFree {
            guard let musicFreeSources,
                  musicFreeSources.isAvailable(scriptID: payload.scriptID) else {
                return nil
            }
            return musicFreePriority[payload.scriptID]
        }
        guard let source = source(withID: candidate.sourceID), isEnabled(source.id) else { return nil }
        return jsonPriority[source.id]
    }

    private func candidateQualities(_ candidate: TrackCandidate) -> [AudioQuality] {
        if let payload = candidate.lx {
            return lxSources?.qualities(for: payload.platform) ?? []
        }
        if let payload = candidate.musicFree {
            guard let musicFreeSources else { return [] }
            let qualities = musicFreeSources.qualities(for: payload)
            return qualities.isEmpty ? candidate.qualities : qualities
        }
        guard let source = source(withID: candidate.sourceID), isEnabled(source.id) else { return [] }
        return source.qualities
    }

    private func resolveStream(
        candidate: TrackCandidate,
        source: MusicSourceConfig,
        quality: AudioQuality,
        mirror: SourceMirror? = nil,
        recordHealth: Bool = true
    ) async throws -> ResolvedPlayback {
        let template = source.endpoints.stream
        let variables = [
            "id": candidate.remoteID,
            "quality": quality.rawValue,
            "title": candidate.title,
            "artist": candidate.artist
        ]
        let payload = try await fetchPayload(
            source: source,
            kind: .stream,
            variables: variables,
            timeout: 15,
            requiresJSON: !template.urlPath.isEmpty,
            mirror: mirror,
            recordHealth: recordHealth
        )

        var rawURL: String?
        if template.urlPath.isEmpty {
            rawURL = payload.rawString
        } else if let json = payload.json {
            rawURL = JSONTraversal.string(JSONTraversal.value(at: template.urlPath, in: json))
        }

        guard let raw = rawURL?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            throw SourceClientError.emptyStreamURL
        }
        guard let base = URL(string: payload.mirror.baseURL),
              let url = SourceRequestBuilder.resolveURL(raw, against: base),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw SourceClientError.invalidURL(raw)
        }

        let headers = SourceRequestBuilder.playbackHeaders(source: source, variables: variables)
        return ResolvedPlayback(url: url, quality: quality, sourceName: source.name, headers: headers)
    }

    // MARK: - Lyrics

    func fetchLyrics(for track: Track) async -> ParsedLyrics? {
        guard track.kind == .remote else { return nil }
        for candidate in await playbackCandidates(for: track) {
            if let payload = candidate.musicFree {
                if let musicFreeSources,
                   let parsed = await musicFreeSources.lyrics(for: payload),
                   !parsed.isEmpty {
                    return parsed
                }
                continue
            }
            guard let source = source(withID: candidate.sourceID),
                  isEnabled(source.id),
                  let lyric = source.endpoints.lyric else { continue }
            let variables = [
                "id": candidate.remoteID,
                "title": candidate.title,
                "artist": candidate.artist
            ]
            do {
                let requiresJSON = !lyric.lyricPath.isEmpty
                let payload = try await fetchPayload(
                    source: source,
                    kind: .lyric,
                    variables: variables,
                    timeout: 15,
                    requiresJSON: requiresJSON
                )
                var rawLyric: String?
                if requiresJSON {
                    if let json = payload.json {
                        rawLyric = JSONTraversal.string(JSONTraversal.value(at: lyric.lyricPath, in: json))
                    }
                } else {
                    rawLyric = payload.rawString
                }
                guard let lrc = rawLyric?.trimmingCharacters(in: .whitespacesAndNewlines), !lrc.isEmpty else {
                    continue
                }
                var translation: String?
                if let translationPath = lyric.translationPath,
                   !translationPath.isEmpty,
                   let json = payload.json {
                    translation = JSONTraversal.string(JSONTraversal.value(at: translationPath, in: json))
                }
                let parsed = LyricParser.parse(lrc: lrc, translation: translation)
                if !parsed.isEmpty { return parsed }
            } catch is CancellationError {
                return nil
            } catch {
                continue
            }
        }
        return nil
    }

    // MARK: - Low-level request execution

    private func fetchPayload(
        source: MusicSourceConfig,
        kind: EndpointKind,
        variables: [String: String],
        timeout: TimeInterval,
        requiresJSON: Bool,
        mirror: SourceMirror? = nil,
        recordHealth: Bool = true
    ) async throws -> MirrorPayload {
        let mirrors = mirror.map { [$0] } ?? orderedMirrors(for: source)
        guard !mirrors.isEmpty else {
            throw SourceClientError.noEnabledMirrors(sourceName: source.name)
        }
        guard let endpoint = source.endpoints.request(for: kind) else {
            throw SourceClientError.invalidPayload(
                String(localized: "「\(source.name)」未配置此接口。")
            )
        }

        var lastError: Error = SourceClientError.invalidPayload(
            String(localized: "未知错误")
        )
        for candidateMirror in mirrors {
            if Task.isCancelled { throw CancellationError() }
            do {
                var request = try SourceRequestBuilder.makeRequest(
                    source: source,
                    mirror: candidateMirror,
                    endpoint: endpoint,
                    variables: variables,
                    timeout: timeout
                )
                let started = Date()
                // Search/stream/health responses must be fresh; a cached JSON
                // response can mask a broken source or stale song ID.
                request.cachePolicy = .reloadIgnoringLocalCacheData
                let (data, response) = try await URLSession.shared.data(for: request)
                let latency = max(1, Int(Date().timeIntervalSince(started) * 1000))
                guard let http = response as? HTTPURLResponse else {
            throw SourceClientError.invalidPayload(
                String(localized: "服务端返回了无效响应。")
            )
                }
                guard (200..<300).contains(http.statusCode) else {
                    throw SourceClientError.badStatus(http.statusCode)
                }
                guard !data.isEmpty else {
                    throw SourceClientError.emptyResponse
                }

                var json: Any?
                if requiresJSON {
                    do {
                        json = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
                    } catch {
                        throw SourceClientError.invalidJSON
                    }
                }

                if recordHealth {
                    recordSuccess(
                        sourceID: source.id,
                        baseURL: candidateMirror.baseURL,
                        latencyMs: latency
                    )
                }
                return MirrorPayload(
                    json: json,
                    rawString: requiresJSON ? nil : String(data: data, encoding: .utf8),
                    mirror: candidateMirror,
                    latencyMs: latency
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                    throw CancellationError()
                }
                if recordHealth {
                    recordFailure(
                        sourceID: source.id,
                        baseURL: candidateMirror.baseURL,
                        message: error.localizedDescription
                    )
                }
                lastError = error
            }
        }
        throw SourceClientError.allMirrorsFailed(
            sourceName: source.name,
            lastMessage: lastError.localizedDescription
        )
    }
}
