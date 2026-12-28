import Foundation
import Combine

// MARK: - Public result models

/// The three families of playable sources the app can probe.
enum SourceHealthKind: String, CaseIterable, Identifiable, Hashable, Sendable, Codable {
    case json
    case lx
    case musicFree

    var id: String { rawValue }

    var title: String {
        switch self {
        case .json:
            return String(localized: "JSON 音源")
        case .lx:
            return String(localized: "洛雪 JS 音源")
        case .musicFree:
            return String(localized: "MusicFree 音源")
        }
    }
}

/// Outcome of a health probe from the UI's point of view.
///
/// `unhealthy` is a definitive failure and is eligible for automatic disabling.
/// `transientFailure` (network, timeout, rate limiting) is reported but never
/// triggers an automatic disable. `unsupported` means the source cannot be
/// probed through search (for example a MusicFree plugin that only resolves
/// media) and is also never treated as a failure.
enum SourceHealthStatus: String, Sendable, Equatable, Codable {
    case healthy
    case unhealthy
    case transientFailure
    case unsupported
    case cancelled
}

struct SourceHealthResult: Identifiable, Equatable, Sendable, Codable {
    let kind: SourceHealthKind
    /// JSON source id, imported LX script UUID string, or MusicFree plugin UUID string.
    let sourceID: String
    let name: String
    let status: SourceHealthStatus
    let message: String?
    let checkedAt: Date
    /// True when this check turned an enabled source off because the probe
    /// produced a definitive failure while `autoDisableFailures` was on.
    var autoDisabled: Bool

    var id: String { "\(kind.rawValue):\(sourceID)" }
    /// Convenience for list cells: only a verified-working source is successful.
    var success: Bool { status == .healthy }
    /// Alias for callers that use the "error message" naming.
    var errorMessage: String? { status == .healthy ? nil : message }
    var isUnsupported: Bool { status == .unsupported }
    var isTransientFailure: Bool { status == .transientFailure }
    var wasCancelled: Bool { status == .cancelled }
}

struct SourceHealthProgress: Equatable, Sendable {
    var done: Int = 0
    var total: Int = 0

    var fraction: Double {
        total > 0 ? Double(done) / Double(total) : 0
    }
    var remaining: Int { max(0, total - done) }
    var isComplete: Bool { total > 0 && done >= total }
}

// MARK: - Manager probe contract

/// What a manager's probe returns. The health center adds identity, timestamp
/// and any auto-disable decision.
enum SourceProbeStatus: Sendable, Equatable {
    case healthy
    case unhealthy
    case transientFailure
    case unsupported
    case cancelled
}

struct SourceProbeOutcome: Sendable, Equatable {
    let status: SourceProbeStatus
    let message: String?

    static func healthy(_ message: String? = nil) -> SourceProbeOutcome {
        SourceProbeOutcome(status: .healthy, message: message)
    }

    static func unhealthy(_ message: String? = nil) -> SourceProbeOutcome {
        SourceProbeOutcome(status: .unhealthy, message: message)
    }

    static func transientFailure(_ message: String? = nil) -> SourceProbeOutcome {
        SourceProbeOutcome(status: .transientFailure, message: message)
    }

    static func unsupported(_ message: String? = nil) -> SourceProbeOutcome {
        SourceProbeOutcome(status: .unsupported, message: message)
    }

    static let cancelled = SourceProbeOutcome(status: .cancelled, message: nil)
}

/// Shared error classification used by all three source managers.
///
/// The rules deliberately err on the side of "transient": a flaky network,
/// timeout or HTTP 429/5xx must never turn into an automatic disable. Only
/// errors that clearly describe a bad configuration, an empty search or a
/// rejected stream are definitive.
enum SourceProbeHeuristics {
    static func outcome(for error: Error) -> SourceProbeOutcome {
        if error is CancellationError || Task.isCancelled {
            return .cancelled
        }
        if let urlError = error as? URLError {
            if urlError.code == .cancelled { return .cancelled }
            if isTransientURLError(urlError.code) {
                return .transientFailure(urlError.localizedDescription)
            }
            return .unhealthy(urlError.localizedDescription)
        }
        if let sourceError = error as? SourceClientError {
            switch sourceError {
            case .badStatus(let code):
                let message = sourceError.localizedDescription
                return isTransientHTTPStatus(code)
                    ? .transientFailure(message)
                    : .unhealthy(message)
            case .allMirrorsFailed(_, let lastMessage):
                return outcome(forMessage: lastMessage)
            default:
                return outcome(forMessage: sourceError.localizedDescription)
            }
        }
        if let searchError = error as? LXPlatformSearchError {
            switch searchError {
            case .badStatus(let code):
                let message = searchError.localizedDescription
                return isTransientHTTPStatus(code)
                    ? .transientFailure(message)
                    : .unhealthy(message)
            case .service(let message), .invalidPayload(let message):
                return outcome(forMessage: message)
            case .invalidURL:
                return .unhealthy(searchError.localizedDescription)
            }
        }
        if let runtimeError = error as? LXScriptRuntimeError {
            switch runtimeError {
            case .initializationTimedOut, .invocationTimedOut:
                return .transientFailure(runtimeError.localizedDescription)
            case .disposed:
                return .cancelled
            case .handlerFailed(let message), .requestFailed(let message):
                return outcome(forMessage: message)
            default:
                return outcome(forMessage: runtimeError.localizedDescription)
            }
        }
        if let runtimeError = error as? MusicFreeRuntimeError {
            switch runtimeError {
            case .initializationTimedOut, .invocationTimedOut:
                return .transientFailure(runtimeError.localizedDescription)
            case .disposed:
                return .cancelled
            case .handlerFailed(let message), .requestFailed(let message):
                return outcome(forMessage: message)
            default:
                return outcome(forMessage: runtimeError.localizedDescription)
            }
        }
        return outcome(forMessage: error.localizedDescription)
    }

    static func outcome(forMessage message: String?) -> SourceProbeOutcome {
        guard let message, !message.isEmpty else {
            return .unhealthy(String(localized: "未知错误"))
        }
        if isTransient(message: message) {
            return .transientFailure(message)
        }
        return .unhealthy(message)
    }

    static func isTransient(message: String) -> Bool {
        let lower = message.lowercased()
        let patterns = [
            "timed out", "timeout", "超时",
            "network", "网络", "offline", "not connected", "connection",
            "连接失败", "无法连接", "unable to connect", "could not connect",
            "temporarily", "暂时", "try again", "稍后重试",
            "rate limit", "too many requests", "请求过于频繁", "频繁",
            "dns", "hostname could not be found", "429",
            "server error", "服务器错误", "服务器异常",
            "service unavailable", "服务不可用", "bad gateway", "网关",
            "502", "503", "504",
            "nsurlerrordomain", "未能完成操作", "could not complete",
            "-1001", "-1003", "-1004", "-1005", "-1006",
            "-1009", "-1018", "-1020", "-1200"
        ]
        if patterns.contains(where: { lower.contains($0) }) {
            return true
        }
        // HTTP 408/425/429 and 5xx responses are treated as transient even when
        // a script or plugin only surfaces the status code as text.
        if lower.range(
            of: "http\\s*(408|425|429|5\\d\\d)",
            options: .regularExpression
        ) != nil {
            return true
        }
        return false
    }

    private static func isTransientURLError(_ code: URLError.Code) -> Bool {
        switch code {
        case .timedOut,
             .notConnectedToInternet,
             .networkConnectionLost,
             .cannotConnectToHost,
             .cannotFindHost,
             .dnsLookupFailed,
             .secureConnectionFailed,
             .internationalRoamingOff,
             .dataNotAllowed,
             .cannotLoadFromNetwork:
            return true
        default:
            return false
        }
    }

    private static func isTransientHTTPStatus(_ code: Int) -> Bool {
        code == 408 || code == 425 || code == 429 || (500...599).contains(code)
    }
}

// MARK: - Health center

/// Probes enabled sources with a real search + stream resolution and records
/// the outcome. Definitive failures can be auto-disabled; transient network
/// failures, cancellation and "unsupported search" never turn a source off.
@MainActor
final class SourceHealthCenter: ObservableObject {
    static let defaultProbeQueries: [String] = ["晴天", "周杰伦"]
    static let maxProbeQueries = 5
    static let defaultProbeQuery = defaultProbeQueries.joined(separator: ", ")
    static let maxConcurrentProbes = 3
    static let retryDelayNanoseconds: UInt64 = 900_000_000
    private static let preferencesFileName = "source-health.json"
    private static let resultsFileName = "source-health-results.json"

    @Published private(set) var isChecking = false
    @Published private(set) var progress = SourceHealthProgress()
    @Published private(set) var results: [SourceHealthResult] = []
    /// Timestamp of the most recent write of the persisted result list.
    @Published private(set) var lastResultsSavedAt: Date?
    /// Persisted setting. When on, definitive probe failures disable the source.
    @Published var autoDisableFailures: Bool {
        didSet {
            guard oldValue != autoDisableFailures else { return }
            persistPreferences()
        }
    }
    /// Editable text for the keywords used by real search/resolve probes.
    /// Accepts comma / Chinese comma / semicolon / newline separated values.
    @Published var probeQuery: String {
        didSet {
            guard oldValue != probeQuery else { return }
            persistPreferences()
        }
    }

    let registry: SourceRegistry
    let lxSources: LXSourceManager
    let musicFreeSources: MusicFreeSourceManager

    private var checkTask: Task<Void, Never>?
    private var runGeneration = 0
    private var cancellationRequested = false

    init(
        registry: SourceRegistry,
        lxSources: LXSourceManager,
        musicFreeSources: MusicFreeSourceManager
    ) {
        self.registry = registry
        self.lxSources = lxSources
        self.musicFreeSources = musicFreeSources
        let saved = DiskStore.load(
            Preferences.self,
            from: SourceHealthCenter.preferencesFileName
        )
        self.autoDisableFailures = saved?.autoDisableFailures ?? true
        self.probeQuery = SourceHealthCenter.normalizedProbeQueryText(saved?.probeQuery ?? "")
        let loadedResults = DiskStore.load(
            [SourceHealthResult].self,
            from: SourceHealthCenter.resultsFileName
        ) ?? []
        self.results = loadedResults.filter { result in
            SourceHealthCenter.sourcePresent(
                kind: result.kind,
                sourceID: result.sourceID,
                registry: registry,
                lxSources: lxSources,
                musicFreeSources: musicFreeSources
            )
        }
    }

    // MARK: - Progress conveniences

    var done: Int { progress.done }
    var total: Int { progress.total }
    var progressFraction: Double { progress.fraction }
    var isComplete: Bool { progress.isComplete }

    // MARK: - Check APIs

    /// Checks every enabled JSON, LX and MusicFree source. Results and progress
    /// are published incrementally; previously saved results stay visible and
    /// are replaced per source as the check progresses. A concurrent call is
    /// ignored.
    func checkAll() async {
        guard let generation = beginCheck() else { return }
        await performCheckAll(generation: generation)
        finishCheck(generation: generation)
    }

    /// Starts a managed check of every enabled source and returns immediately.
    /// Use `cancel()` to stop it (RootView does this when the app backgrounds).
    func startCheckAll() {
        guard let generation = beginCheck() else { return }
        checkTask = Task { [weak self] in
            guard let self else { return }
            await self.performCheckAll(generation: generation)
            self.finishCheck(generation: generation)
        }
    }

    /// Checks one source explicitly, even when it is currently disabled.
    func checkSource(kind: SourceHealthKind, sourceID: String) async {
        guard let generation = beginCheck() else { return }
        guard let target = target(kind: kind, sourceID: sourceID) else {
            finishCheck(generation: generation)
            return
        }
        removeResult(kind: kind, sourceID: sourceID)
        progress = SourceHealthProgress(done: 0, total: 1)
        await run(targets: [target], generation: generation)
        finishCheck(generation: generation)
    }

    /// Starts a managed single-source check and returns immediately.
    func startCheckSource(kind: SourceHealthKind, sourceID: String) {
        guard let generation = beginCheck() else { return }
        guard let target = target(kind: kind, sourceID: sourceID) else {
            finishCheck(generation: generation)
            return
        }
        removeResult(kind: kind, sourceID: sourceID)
        progress = SourceHealthProgress(done: 0, total: 1)
        checkTask = Task { [weak self] in
            guard let self else { return }
            await self.run(targets: [target], generation: generation)
            self.finishCheck(generation: generation)
        }
    }

    /// Requests cancellation. In-flight probes finish, but no further probes
    /// are scheduled and no source is disabled after this call.
    func cancel() {
        cancellationRequested = true
        checkTask?.cancel()
    }

    /// Clears results/preferences and cancels any running check. Used by the
    /// app's "reset all data" action.
    func reset() {
        cancel()
        runGeneration &+= 1
        isChecking = false
        checkTask = nil
        cancellationRequested = false
        results = []
        progress = SourceHealthProgress()
        probeQuery = Self.defaultProbeQuery
        autoDisableFailures = true
        lastResultsSavedAt = nil
        DiskStore.remove(Self.preferencesFileName)
        DiskStore.remove(Self.resultsFileName)
    }

    // MARK: - Result lookup / source enablement

    /// Parsed, de-duplicated and count-limited probe keywords, falling back to
    /// the built-in defaults when the text is empty.
    var probeQueries: [String] {
        Self.parseProbeQueries(from: probeQuery)
    }

    /// Replaces the editable keyword text. The stored text is normalized to
    /// the parsed list and persisted immediately.
    func updateProbeQuery(_ text: String) {
        let normalized = Self.normalizedProbeQueryText(text)
        guard probeQuery != normalized else { return }
        probeQuery = normalized
    }

    /// Results whose source still exists. Persisted results can outlive a
    /// deleted source; those entries are hidden from the UI instead of
    /// being shown as if they were still actionable.
    var visibleResults: [SourceHealthResult] {
        results.filter { sourceExists(kind: $0.kind, sourceID: $0.sourceID) }
    }

    /// Most recent `checkedAt` among currently visible results.
    var lastCheckedAt: Date? {
        visibleResults.map(\.checkedAt).max()
    }

    func sourceExists(kind: SourceHealthKind, sourceID: String) -> Bool {
        Self.sourcePresent(
            kind: kind,
            sourceID: sourceID,
            registry: registry,
            lxSources: lxSources,
            musicFreeSources: musicFreeSources
        )
    }

    func result(kind: SourceHealthKind, sourceID: String) -> SourceHealthResult? {
        results.first { $0.kind == kind && $0.sourceID == sourceID }
    }

    func result(forJSONSourceID sourceID: String) -> SourceHealthResult? {
        result(kind: .json, sourceID: sourceID)
    }

    func result(forLXSourceID id: UUID) -> SourceHealthResult? {
        result(kind: .lx, sourceID: id.uuidString)
    }

    func result(forMusicFreeSourceID id: UUID) -> SourceHealthResult? {
        result(kind: .musicFree, sourceID: id.uuidString)
    }

    func isSourceEnabled(kind: SourceHealthKind, sourceID: String) -> Bool {
        switch kind {
        case .json:
            guard registry.source(withID: sourceID) != nil else { return false }
            return registry.isEnabled(sourceID)
        case .lx:
            guard let id = UUID(uuidString: sourceID) else { return false }
            return lxSources.isEnabled(id)
        case .musicFree:
            guard let id = UUID(uuidString: sourceID) else { return false }
            return musicFreeSources.isEnabled(id)
        }
    }

    /// Re-enable (or disable) a source from a health result. This is a thin
    /// convenience over the per-manager toggles for UI callers.
    func setSourceEnabled(_ enabled: Bool, kind: SourceHealthKind, sourceID: String) {
        switch kind {
        case .json:
            registry.setEnabled(enabled, sourceID: sourceID)
        case .lx:
            guard let id = UUID(uuidString: sourceID) else { return }
            lxSources.setEnabled(enabled, for: id)
        case .musicFree:
            guard let id = UUID(uuidString: sourceID) else { return }
            musicFreeSources.setEnabled(enabled, for: id)
        }
    }

    // MARK: - Run coordination

    private struct Target: Sendable {
        let kind: SourceHealthKind
        let sourceID: String
        let name: String
    }

    private struct Preferences: Codable {
        var autoDisableFailures: Bool
        var probeQuery: String?

        init(autoDisableFailures: Bool = true, probeQuery: String? = nil) {
            self.autoDisableFailures = autoDisableFailures
            self.probeQuery = probeQuery
        }

        enum CodingKeys: String, CodingKey {
            case autoDisableFailures
            case probeQuery
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            autoDisableFailures = try container.decodeIfPresent(Bool.self, forKey: .autoDisableFailures) ?? true
            probeQuery = try? container.decodeIfPresent(String.self, forKey: .probeQuery)
        }
    }

    /// Marks a check as running. Returns a generation token, or nil when
    /// another check already owns the center.
    private func beginCheck() -> Int? {
        guard !isChecking else { return nil }
        isChecking = true
        runGeneration &+= 1
        cancellationRequested = false
        progress = SourceHealthProgress(done: 0, total: 0)
        return runGeneration
    }

    private func finishCheck(generation: Int) {
        guard runGeneration == generation else { return }
        isChecking = false
        checkTask = nil
        persistResults()
    }

    private func performCheckAll(generation: Int) async {
        // Make sure enabled managers have finished their normal launch
        // initialization so failed states are visible to the probes.
        await lxSources.start()
        await musicFreeSources.start()
        guard !shouldStop(generation: generation) else { return }
        guard runGeneration == generation else { return }
        let targets = enabledTargets()
        progress = SourceHealthProgress(done: 0, total: targets.count)
        guard !targets.isEmpty else { return }
        await run(targets: targets, generation: generation)
    }

    private func run(targets: [Target], generation: Int) async {
        guard !targets.isEmpty else { return }
        let queries = probeQueries
        var nextIndex = 0
        let initialCount = min(Self.maxConcurrentProbes, targets.count)

        await withTaskGroup(of: SourceHealthResult.self) { group in
            for _ in 0..<initialCount {
                let target = targets[nextIndex]
                nextIndex += 1
                group.addTask { [weak self] in
                    guard let self else {
                        return SourceHealthResult(
                            kind: target.kind,
                            sourceID: target.sourceID,
                            name: target.name,
                            status: .cancelled,
                            message: nil,
                            checkedAt: Date(),
                            autoDisabled: false
                        )
                    }
                    return await self.probeTarget(
                        target,
                        queries: queries,
                        generation: generation
                    )
                }
            }

            while let result = await group.next() {
                await self.apply(result, generation: generation)
                if !(await self.shouldStop(generation: generation)),
                   nextIndex < targets.count {
                    let target = targets[nextIndex]
                    nextIndex += 1
                    group.addTask { [weak self] in
                        guard let self else {
                            return SourceHealthResult(
                                kind: target.kind,
                                sourceID: target.sourceID,
                                name: target.name,
                                status: .cancelled,
                                message: nil,
                                checkedAt: Date(),
                                autoDisabled: false
                            )
                        }
                        return await self.probeTarget(
                            target,
                            queries: queries,
                            generation: generation
                        )
                    }
                }
            }
        }
    }

    private func probeTarget(
        _ target: Target,
        queries: [String],
        generation: Int
    ) async -> SourceHealthResult {
        // The keywords are tried in order, but the whole target is bounded to
        // two single-probe deadlines. That keeps the default two-keyword list
        // fully testable while preventing a long keyword list from multiplying
        // the check duration without limit.
        let deadline = Date().addingTimeInterval(
            timeout(for: target.kind, retry: false) * 2
        )
        var testedQueries: [String] = []
        var lastUnhealthyMessage: String?
        var lastTransientMessage: String?
        var lastTransientQuery: String?
        var stoppedBeforeAllKeywords = false

        for query in queries {
            if shouldStop(generation: generation) {
                return healthResult(for: target, status: .cancelled, message: nil)
            }
            let remaining = deadline.timeIntervalSinceNow
            guard remaining >= 1 else {
                stoppedBeforeAllKeywords = true
                break
            }
            let outcome = await probeOnce(
                target,
                query: query,
                timeout: min(timeout(for: target.kind, retry: false), remaining)
            )
            if shouldStop(generation: generation) {
                return healthResult(for: target, status: .cancelled, message: nil)
            }
            testedQueries.append(query)
            switch outcome.status {
            case .healthy:
                return healthResult(for: target, status: .healthy, message: outcome.message)
            case .unsupported:
                return healthResult(for: target, status: .unsupported, message: outcome.message)
            case .cancelled:
                return healthResult(for: target, status: .cancelled, message: outcome.message)
            case .unhealthy:
                lastUnhealthyMessage = outcome.message
            case .transientFailure:
                lastTransientMessage = outcome.message
                lastTransientQuery = query
            }
        }

        // One bounded retry for a transient failure, only after every keyword
        // has been tried and only while the target deadline still permits it.
        if let retryQuery = lastTransientQuery,
           !shouldStop(generation: generation) {
            let retryDelay = TimeInterval(Self.retryDelayNanoseconds) / 1_000_000_000
            if deadline.timeIntervalSinceNow > retryDelay + 2 {
                try? await Task.sleep(nanoseconds: Self.retryDelayNanoseconds)
                if shouldStop(generation: generation) {
                    return healthResult(for: target, status: .cancelled, message: nil)
                }
                let remaining = deadline.timeIntervalSinceNow
                if remaining >= 1 {
                    let outcome = await probeOnce(
                        target,
                        query: retryQuery,
                        timeout: min(timeout(for: target.kind, retry: true), remaining)
                    )
                    if shouldStop(generation: generation) {
                        return healthResult(for: target, status: .cancelled, message: nil)
                    }
                    switch outcome.status {
                    case .healthy:
                        return healthResult(for: target, status: .healthy, message: outcome.message)
                    case .unsupported:
                        return healthResult(for: target, status: .unsupported, message: outcome.message)
                    case .cancelled:
                        return healthResult(for: target, status: .cancelled, message: outcome.message)
                    case .transientFailure:
                        lastTransientMessage = outcome.message
                    case .unhealthy:
                        lastUnhealthyMessage = outcome.message
                    }
                }
            }
        }

        guard !testedQueries.isEmpty else {
            return healthResult(
                for: target,
                status: .transientFailure,
                message: String(localized: "检测超时，未能在时限内测试任何关键词")
            )
        }

        let testedList = testedQueries.joined(separator: "、")
        let missedKeywords = stoppedBeforeAllKeywords || testedQueries.count < queries.count

        if let transientMessage = lastTransientMessage {
            let message: String
            if missedKeywords {
                message = String(
                    localized: "检测超时，已测试关键词（\(testedList)）存在暂时性失败；最后错误：\(transientMessage)"
                )
            } else {
                message = String(
                    localized: "已测试关键词（\(testedList)）存在暂时性失败；最后错误：\(transientMessage)"
                )
            }
            return healthResult(for: target, status: .transientFailure, message: message)
        }

        let lastError = lastUnhealthyMessage ?? String(localized: "未知错误")
        if missedKeywords {
            return healthResult(
                for: target,
                status: .transientFailure,
                message: String(
                    localized: "检测超时，未能在时限内测试全部 \(queries.count) 个关键词；最后错误：\(lastError)"
                )
            )
        }
        return healthResult(
            for: target,
            status: .unhealthy,
            message: String(
                localized: "全部关键词（\(testedList)）检测失败；最后错误：\(lastError)"
            )
        )
    }

    private func healthResult(
        for target: Target,
        status: SourceHealthStatus,
        message: String?
    ) -> SourceHealthResult {
        SourceHealthResult(
            kind: target.kind,
            sourceID: target.sourceID,
            name: target.name,
            status: status,
            message: message,
            checkedAt: Date(),
            autoDisabled: false
        )
    }

    private func probeOnce(
        _ target: Target,
        query: String,
        timeout: TimeInterval
    ) async -> SourceProbeOutcome {
        switch target.kind {
        case .json:
            return await registry.probe(
                sourceID: target.sourceID,
                query: query,
                timeout: timeout
            )
        case .lx:
            guard let id = UUID(uuidString: target.sourceID) else {
                return .unhealthy(String(localized: "未找到该 JS 音源"))
            }
            return await lxSources.probe(
                sourceID: id,
                query: query,
                timeout: timeout
            )
        case .musicFree:
            guard let id = UUID(uuidString: target.sourceID) else {
                return .unhealthy(String(localized: "未找到该 MusicFree 音源"))
            }
            return await musicFreeSources.probe(
                sourceID: id,
                query: query,
                timeout: timeout
            )
        }
    }

    /// Applies one probe result, auto-disabling only definitive failures and
    /// only when no cancellation has been requested.
    private func apply(_ raw: SourceHealthResult, generation: Int) {
        guard runGeneration == generation else { return }
        var result = raw
        if result.status == .unhealthy,
           autoDisableFailures,
           !cancellationRequested,
           !Task.isCancelled,
           isSourceEnabled(kind: result.kind, sourceID: result.sourceID) {
            setSourceEnabled(false, kind: result.kind, sourceID: result.sourceID)
            result.autoDisabled = true
        }
        upsert(result)
        progress = SourceHealthProgress(
            done: min(progress.total, progress.done + 1),
            total: progress.total
        )
    }

    private func shouldStop(generation: Int) -> Bool {
        generation != runGeneration || Task.isCancelled || cancellationRequested
    }

    private func upsert(_ result: SourceHealthResult) {
        if let index = results.firstIndex(where: { $0.id == result.id }) {
            results[index] = result
        } else {
            results.append(result)
        }
        persistResults()
    }

    private func removeResult(kind: SourceHealthKind, sourceID: String) {
        results.removeAll { $0.kind == kind && $0.sourceID == sourceID }
    }

    private func timeout(for kind: SourceHealthKind, retry: Bool) -> TimeInterval {
        switch kind {
        case .json:
            return retry ? 15 : 25
        case .lx:
            return retry ? 30 : 50
        case .musicFree:
            return retry ? 20 : 35
        }
    }

    // MARK: - Targets & persistence

    private func enabledTargets() -> [Target] {
        var targets: [Target] = []
        targets.reserveCapacity(
            registry.enabledSources.count
                + lxSources.items.count
                + musicFreeSources.items.count
        )

        for source in registry.enabledSources {
            targets.append(
                Target(kind: .json, sourceID: source.id, name: source.name)
            )
        }
        for item in lxSources.items where item.record.enabled {
            targets.append(
                Target(
                    kind: .lx,
                    sourceID: item.id.uuidString,
                    name: item.record.metadata.name
                )
            )
        }
        for item in musicFreeSources.items where item.record.enabled {
            targets.append(
                Target(
                    kind: .musicFree,
                    sourceID: item.id.uuidString,
                    name: item.displayName
                )
            )
        }
        return targets
    }

    private func target(kind: SourceHealthKind, sourceID: String) -> Target? {
        switch kind {
        case .json:
            guard let source = registry.source(withID: sourceID) else { return nil }
            return Target(kind: .json, sourceID: source.id, name: source.name)
        case .lx:
            guard let id = UUID(uuidString: sourceID),
                  let item = lxSources.items.first(where: { $0.id == id }) else {
                return nil
            }
            return Target(kind: .lx, sourceID: item.id.uuidString, name: item.record.metadata.name)
        case .musicFree:
            guard let id = UUID(uuidString: sourceID),
                  let item = musicFreeSources.items.first(where: { $0.id == id }) else {
                return nil
            }
            return Target(kind: .musicFree, sourceID: item.id.uuidString, name: item.displayName)
        }
    }

    private func persistPreferences() {
        DiskStore.save(
            Preferences(
                autoDisableFailures: autoDisableFailures,
                probeQuery: Self.normalizedProbeQueryText(probeQuery)
            ),
            to: Self.preferencesFileName
        )
    }

    /// Results are written after every upsert and once a check ends, so a
    /// relaunch can immediately present the last known health state.
    private func persistResults() {
        DiskStore.save(visibleResults, to: Self.resultsFileName)
        lastResultsSavedAt = Date()
    }

    // MARK: - Keyword parsing & source existence

    /// Splits the editable text on comma / Chinese comma / enumeration comma /
    /// semicolon / newline, trims each keyword, removes duplicates and keeps at most
    /// `maxProbeQueries`. An empty result falls back to `defaultProbeQueries`.
    static func parseProbeQueries(from text: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",，;；、\n\r")
        var seen: Set<String> = []
        var keywords: [String] = []
        for rawKeyword in text.components(separatedBy: separators) {
            let keyword = rawKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !keyword.isEmpty, !seen.contains(keyword) else { continue }
            seen.insert(keyword)
            keywords.append(keyword)
            if keywords.count >= maxProbeQueries { break }
        }
        return keywords.isEmpty ? defaultProbeQueries : keywords
    }

    static func normalizedProbeQueryText(_ text: String) -> String {
        parseProbeQueries(from: text).joined(separator: ", ")
    }

    private static func sourcePresent(
        kind: SourceHealthKind,
        sourceID: String,
        registry: SourceRegistry,
        lxSources: LXSourceManager,
        musicFreeSources: MusicFreeSourceManager
    ) -> Bool {
        switch kind {
        case .json:
            return registry.source(withID: sourceID) != nil
        case .lx:
            guard let id = UUID(uuidString: sourceID) else { return false }
            return lxSources.items.contains { $0.id == id }
        case .musicFree:
            guard let id = UUID(uuidString: sourceID) else { return false }
            return musicFreeSources.items.contains { $0.id == id }
        }
    }
}
