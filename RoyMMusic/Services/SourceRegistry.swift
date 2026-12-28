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
    }

    func toggleEnabled(_ sourceID: String) {
        if disabledSourceIDs.contains(sourceID) {
            disabledSourceIDs.remove(sourceID)
        } else {
            disabledSourceIDs.insert(sourceID)
        }
        persistState()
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
        let batches = await withTaskGroup(of: SourceBatchOutcome.self, returning: [SourceBatchOutcome].self) { group in
            for (order, source) in active.enumerated() {
                group.addTask {
                    await self.searchOne(source: source, order: order, query: trimmed, limit: limitPerSource)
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

        if let lxSources {
            let lxOutcome = await lxSources.searchAll(query: trimmed, limit: limitPerSource)
            failures.append(contentsOf: lxOutcome.failures)
            merge(lxOutcome.candidates)
        }

        if let musicFreeSources {
            let musicFreeOutcome = await musicFreeSources.searchAll(
                query: trimmed,
                limit: limitPerSource
            )
            failures.append(contentsOf: musicFreeOutcome.failures)
            merge(musicFreeOutcome.candidates)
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

    // MARK: - Stream resolution

    /// Tries the preferred quality across candidates in source-priority order, then
    /// falls back to lower qualities/sources until one playback URL resolves.
    func resolveRemote(track: Track, preferredQuality: AudioQuality) async throws -> ResolvedPlayback {
        let candidates = orderedCandidates(for: track)
        guard !candidates.isEmpty else {
            throw SourceClientError.invalidPayload(
                String(localized: "《\(track.title)》来自已停用的音源，请先在「音源」中启用对应音源。")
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
                    localized: "无法播放《\(track.title)》：\(lastError.localizedDescription)\(lxPlaybackHint(for: track))"
                )
            )
        }
        if attempts == 0 {
            throw SourceClientError.invalidPayload(
                String(localized: "《\(track.title)》没有可用的音源。\(lxPlaybackHint(for: track))")
            )
        }
            throw SourceClientError.invalidPayload(
                String(localized: "无法播放《\(track.title)》。\(lxPlaybackHint(for: track))")
            )
    }

    private func lxPlaybackHint(for track: Track) -> String {
        if track.allCandidates.contains(where: { $0.lx != nil }) {
            return String(
                localized: "（该曲目使用了洛雪 JS 音源；若脚本搜索正常但无法播放，通常是脚本自己的远程解析服务不可用）"
            )
        }
        if track.allCandidates.contains(where: { $0.musicFree != nil }) {
            return String(
                localized: "（该曲目使用了 MusicFree JS 音源；若搜索正常但无法播放，通常是插件自身的解析接口不可用或需要登录凭据）"
            )
        }
        return ""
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
        for candidate in orderedCandidates(for: track) {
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
                let request = try SourceRequestBuilder.makeRequest(
                    source: source,
                    mirror: candidateMirror,
                    endpoint: endpoint,
                    variables: variables,
                    timeout: timeout
                )
                let started = Date()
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
