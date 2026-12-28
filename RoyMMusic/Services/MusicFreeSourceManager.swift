import Foundation
import Combine

/// Search outcome returned to `SourceRegistry` for the MusicFree side.
struct MusicFreeSearchOutcome: Sendable {
    let candidates: [TrackCandidate]
    let failures: [SourceFailure]
}

/// Owns imported MusicFree plugins, their per-plugin JavaScriptCore runtimes
/// and the MusicFree side of global search, playback and lyrics.
@MainActor
final class MusicFreeSourceManager: ObservableObject {
    @Published private(set) var items: [MusicFreeSourceItem] = []

    nonisolated static let persistedFileName = "musicfree-sources.json"
    nonisolated static let maxScriptBytes = 4_000_000
    nonisolated static let maxSubscriptionBytes = 2_000_000

    private var runtimes: [UUID: MusicFreeScriptRuntime] = [:]
    private var initTasks: [UUID: Task<Void, Never>] = [:]
    private var initTokens: [UUID: UUID] = [:]

    init() {
        if let records = DiskStore.load([MusicFreeSourceRecord].self, from: Self.persistedFileName) {
            items = records.map { MusicFreeSourceItem(record: $0) }
        }
    }

    // MARK: - Availability

    var sourceCount: Int { items.count }

    var enabledSourceCount: Int {
        items.filter { $0.record.enabled }.count
    }

    var readySourceCount: Int {
        items.filter { $0.state == .ready }.count
    }

    var failedSourceCount: Int {
        items.filter { item in
            if case .failed = item.state { return true }
            return false
        }.count
    }

    var availableSourceCount: Int {
        items.filter { $0.record.enabled && $0.state == .ready && $0.record.supportsMusicSearch }.count
    }

    func isEnabled(_ id: UUID) -> Bool {
        items.first(where: { $0.id == id })?.record.enabled ?? false
    }

    var orderedScriptIDs: [UUID] {
        items.map(\.id)
    }

    /// Stable signature used by the home feed to refresh when the set of
    /// available MusicFree sources changes.
    var sourceSignature: String {
        items.filter { $0.record.enabled && $0.state == .ready }
            .map { "\($0.id.uuidString):\($0.record.metadata.platform)" }
            .joined(separator: ",")
    }

    func item(withID id: UUID) -> MusicFreeSourceItem? {
        items.first { $0.id == id }
    }

    func displayName(for id: UUID) -> String {
        items.first { $0.id == id }?.displayName ?? String(localized: "MusicFree 音源")
    }

    func displayName(forSourceID sourceID: String) -> String? {
        guard let id = MusicFreeSourceRecord.scriptID(fromRegistrySourceID: sourceID),
              let item = items.first(where: { $0.id == id }) else {
            return nil
        }
        return item.displayName
    }

    func isAvailable(scriptID: UUID) -> Bool {
        guard let item = items.first(where: { $0.id == scriptID }) else { return false }
        return item.record.enabled && item.state == .ready && runtimes[scriptID] != nil
    }

    func qualities(for payload: MusicFreeTrackPayload) -> [AudioQuality] {
        guard let item = items.first(where: { $0.id == payload.scriptID }) else { return [] }
        let itemKeys = MusicFreeQualityMapper.itemQualityKeys(fromItemJSON: payload.itemJSON)
        return MusicFreeQualityMapper.availableQualities(
            itemQualityKeys: itemKeys,
            pluginQualitys: item.record.qualitys
        )
    }

    // MARK: - Loading and lifecycle

    /// Initializes every enabled plugin that has not been loaded in this
    /// process yet and waits for in-flight initializations. Failed plugins are
    /// intentionally not retried here; use `retryInitialization(for:)`.
    func start() async {
        let idleIDs = items.filter { $0.record.enabled && $0.state == .idle }.map(\.id)
        for id in idleIDs {
            beginInitialization(for: id)
        }
        let pendingIDs = items.filter { $0.record.enabled && initTasks[$0.id] != nil }.map(\.id)
        for id in pendingIDs {
            if Task.isCancelled { break }
            if let task = initTasks[id] {
                await task.value
            }
        }
    }

    func retryInitialization(for id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        switch items[index].state {
        case .initializing, .ready:
            return
        case .idle, .failed:
            break
        }
        initTokens.removeValue(forKey: id)
        initTasks.removeValue(forKey: id)?.cancel()
        if let runtime = runtimes.removeValue(forKey: id) {
            runtime.dispose()
        }
        items[index].state = .idle
        items[index].lastError = nil
        beginInitialization(for: id)
    }

    /// Convenience alias for UI code.
    func retry(_ id: UUID) {
        retryInitialization(for: id)
    }

    func reset() {
        initTasks.values.forEach { $0.cancel() }
        initTasks.removeAll()
        initTokens.removeAll()
        runtimes.values.forEach { $0.dispose() }
        runtimes.removeAll()
        for item in items {
            DiskStore.remove("musicfree-storage-\(item.id.uuidString).json")
        }
        items.removeAll()
        DiskStore.remove(Self.persistedFileName)
    }

    private func beginInitialization(for id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        guard items[index].state == .idle else { return }
        guard runtimes[id] == nil else { return }

        let record = items[index].record
        items[index].state = .initializing
        items[index].lastError = nil
        let token = UUID()
        initTokens[id] = token
        let runtime = MusicFreeScriptRuntime(record: record)
        runtimes[id] = runtime

        let task = Task { [weak self] in
            do {
                let manifest = try await runtime.initialize()
                if Task.isCancelled {
                    self?.failInitialization(
                        id: id,
                        token: token,
                        error: CancellationError(),
                        runtime: runtime
                    )
                    return
                }
                self?.completeInitialization(
                    id: id,
                    token: token,
                    manifest: manifest,
                    runtime: runtime
                )
            } catch {
                self?.failInitialization(id: id, token: token, error: error, runtime: runtime)
            }
        }
        initTasks[id] = task
    }

    private func completeInitialization(
        id: UUID,
        token: UUID,
        manifest: MusicFreePluginManifest,
        runtime: MusicFreeScriptRuntime
    ) {
        guard initTokens[id] == token,
              let index = items.firstIndex(where: { $0.id == id }),
              runtimes[id] === runtime else {
            runtime.dispose()
            return
        }
        initTasks.removeValue(forKey: id)
        initTokens.removeValue(forKey: id)
        items[index].state = .ready
        items[index].lastError = nil
        items[index].lastPlaybackError = nil

        // Reflect what the script actually exports; records loaded from disk
        // may predate fields added by a newer app version.
        var record = items[index].record
        record.metadata = manifest.metadata
        record.supportedSearchTypes = manifest.supportedSearchTypes
        record.qualitys = manifest.qualitys
        record.methodNames = manifest.methodNames
        record.userVariableDescriptors = manifest.userVariables
        items[index].record = record
        persist()
    }

    private func failInitialization(
        id: UUID,
        token: UUID,
        error: Error,
        runtime: MusicFreeScriptRuntime
    ) {
        guard initTokens[id] == token,
              let index = items.firstIndex(where: { $0.id == id }),
              runtimes[id] === runtime else {
            runtime.dispose()
            return
        }
        initTasks.removeValue(forKey: id)
        initTokens.removeValue(forKey: id)
        runtimes.removeValue(forKey: id)
        runtime.dispose()
        if error is CancellationError {
            items[index].state = .idle
            items[index].lastError = nil
        } else {
            items[index].state = .failed(error.localizedDescription)
            items[index].lastError = error.localizedDescription
        }
    }

    // MARK: - Editing

    /// Values currently stored for a plugin, keyed by the plugin's declared
    /// `userVariables` keys.
    func userVariables(for id: UUID) -> [String: String] {
        items.first(where: { $0.id == id })?.record.userVariables ?? [:]
    }

    /// Persists the user's variables and reloads the plugin so the next
    /// evaluation sees the new values through `env.getUserVariables()`.
    ///
    /// Disabled plugins are updated without being enabled; their runtime is
    /// recreated when they are enabled again. Returns `true` when an enabled
    /// plugin was reinitialized successfully. For enabled plugins, an
    /// initialization failure is thrown after the values have been persisted.
    @discardableResult
    func setUserVariables(for id: UUID, values: [String: String]) async throws -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }) else {
            throw MusicFreeSourceError.notFound
        }
        let normalized = Self.normalizedUserVariables(values)

        // Any pending initialization used the old record, so invalidate it
        // before starting a fresh runtime with the updated values.
        initTokens.removeValue(forKey: id)
        initTasks.removeValue(forKey: id)?.cancel()
        if let previousRuntime = runtimes.removeValue(forKey: id) {
            previousRuntime.dispose()
        }
        items[index].record.userVariables = normalized
        items[index].state = .idle
        items[index].lastError = nil
        items[index].lastPlaybackError = nil
        persist()

        guard items[index].record.enabled else { return false }
        beginInitialization(for: id)
        if let task = initTasks[id] {
            await task.value
        }
        guard let current = items.first(where: { $0.id == id }) else {
            throw MusicFreeSourceError.notFound
        }
        switch current.state {
        case .failed(let message):
            throw MusicFreeSourceError.variableUpdateFailed(current.displayName, message)
        case .ready:
            return true
        case .initializing:
            // A newer save superseded this one; wait for it and report its
            // outcome rather than this call's stale state.
            if let task = initTasks[id] {
                await task.value
            }
            guard let latest = items.first(where: { $0.id == id }) else {
                throw MusicFreeSourceError.notFound
            }
            if case .failed(let message) = latest.state {
                throw MusicFreeSourceError.variableUpdateFailed(latest.displayName, message)
            }
            return latest.state == .ready
        case .idle:
            return false
        }
    }

    nonisolated private static func normalizedUserVariables(
        _ values: [String: String]
    ) -> [String: String] {
        var normalized: [String: String] = [:]
        for (rawKey, rawValue) in values {
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, !value.isEmpty else { continue }
            normalized[key] = value
        }
        return normalized
    }

    func setEnabled(_ enabled: Bool, for id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        guard items[index].record.enabled != enabled else { return }
        items[index].record.enabled = enabled
        if !enabled {
            items[index].lastPlaybackError = nil
        }
        persist()
        guard enabled else { return }
        switch items[index].state {
        case .idle:
            beginInitialization(for: id)
        case .failed:
            retryInitialization(for: id)
        case .initializing, .ready:
            break
        }
    }

    func delete(_ id: UUID) {
        delete(ids: [id])
    }

    /// Deletes every selected plugin, cancelling its initialization, disposing
    /// its runtime and removing its plugin storage. The list is persisted once.
    func delete<S: Sequence>(ids: S) where S.Element == UUID {
        let wanted = Set(ids)
        guard !wanted.isEmpty else { return }
        let removedIDs = items.map(\.id).filter { wanted.contains($0) }
        guard !removedIDs.isEmpty else { return }
        for id in removedIDs {
            initTokens.removeValue(forKey: id)
            initTasks.removeValue(forKey: id)?.cancel()
            if let runtime = runtimes.removeValue(forKey: id) {
                runtime.dispose()
            }
            DiskStore.remove("musicfree-storage-\(id.uuidString).json")
        }
        items.removeAll { wanted.contains($0.id) }
        persist()
    }

    func move(_ id: UUID, by offset: Int) {
        guard offset != 0, let index = items.firstIndex(where: { $0.id == id }) else { return }
        let destination = max(0, min(index + offset, items.count - 1))
        guard destination != index else { return }
        let item = items.remove(at: index)
        items.insert(item, at: destination)
        persist()
    }

    func moveToTop(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }), index > 0 else { return }
        let item = items.remove(at: index)
        items.insert(item, at: 0)
        persist()
    }

    func pin(_ id: UUID) {
        moveToTop(id)
    }

    private func persist() {
        DiskStore.save(items.map(\.record), to: Self.persistedFileName)
    }

    // MARK: - Import

    /// Imports a single plugin from an http(s) URL or a local file URL.
    func importScript(from url: URL) async throws -> MusicFreeSourceRecord {
        if url.isFileURL {
            return try await importScript(fileURL: url)
        }
        let data = try await Self.fetchData(from: url, timeout: 30)
        let text = try Self.pluginText(from: data)
        return try await importScript(text: text, sourceURL: url.absoluteString)
    }

    func importScript(fileURL: URL) async throws -> MusicFreeSourceRecord {
        let accessed = fileURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { fileURL.stopAccessingSecurityScopedResource() }
        }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw MusicFreeImportError.invalidFile(
                String(localized: "无法读取所选文件：\(error.localizedDescription)")
            )
        }
        let text = try Self.pluginText(from: data)
        return try await importScript(text: text, sourceURL: nil)
    }

    @discardableResult
    func importScript(
        text: String,
        sourceURL: String? = nil,
        displayName: String? = nil
    ) async throws -> MusicFreeSourceRecord {
        let prepared = try await Self.prepareSource(
            text: text,
            sourceURL: sourceURL,
            subscriptionName: displayName,
            subscriptionURL: nil
        )
        do {
            return try await commit(prepared).record
        } catch {
            prepared.runtime.dispose()
            throw error
        }
    }

    /// Downloads and imports a MusicFree subscription. The subscription file
    /// itself must be reachable; individual plugin failures are collected in
    /// the returned summary and do not abort the remaining plugins.
    func importSubscription(from url: URL) async throws -> MusicFreeSubscriptionImportResult {
        let data = try await Self.fetchData(from: url, timeout: 30)
        guard data.count <= Self.maxSubscriptionBytes else {
            throw MusicFreeImportError.invalidSubscription(
                String(localized: "订阅文件过大（最多 2 MB）。")
            )
        }
        return try await importSubscription(
            data: data,
            baseURL: url,
            sourceURL: url.absoluteString,
            fallbackTitle: url.lastPathComponent
        )
    }

    /// Imports a subscription supplied as JSON text. `baseURL` is used to
    /// resolve relative plugin URLs; when omitted, relative URLs fail per entry.
    func importSubscription(
        jsonText: String,
        baseURL: URL? = nil
    ) async throws -> MusicFreeSubscriptionImportResult {
        guard let data = jsonText.data(using: .utf8) else {
            throw MusicFreeImportError.invalidSubscription(
                String(localized: "订阅内容不是有效的文本。")
            )
        }
        guard data.count <= Self.maxSubscriptionBytes else {
            throw MusicFreeImportError.invalidSubscription(
                String(localized: "订阅文件过大（最多 2 MB）。")
            )
        }
        return try await importSubscription(
            data: data,
            baseURL: baseURL,
            sourceURL: nil,
            fallbackTitle: nil
        )
    }

    private func importSubscription(
        data: Data,
        baseURL: URL?,
        sourceURL: String?,
        fallbackTitle: String?
    ) async throws -> MusicFreeSubscriptionImportResult {
        let subscription = try MusicFreeSubscriptionParser.parse(data: data, baseURL: baseURL)
        let entries = subscription.entries
        guard !entries.isEmpty else {
            return MusicFreeSubscriptionImportResult(
                title: subscription.title ?? fallbackTitle,
                sourceURL: sourceURL,
                entries: []
            )
        }

        let outcomes = await withTaskGroup(of: MusicFreeSubscriptionElementOutcome.self) { group in
            for (index, entry) in entries.enumerated() {
                group.addTask {
                    guard let pluginURL = entry.resolvedURL else {
                        return MusicFreeSubscriptionElementOutcome(
                            index: index,
                            entry: entry,
                            prepared: nil,
                            failureMessage: String(localized: "无法解析插件链接")
                        )
                    }
                    do {
                        let data = try await Self.fetchData(from: pluginURL, timeout: 30)
                        let text = try Self.pluginText(from: data)
                        let prepared = try await Self.prepareSource(
                            text: text,
                            sourceURL: pluginURL.absoluteString,
                            subscriptionName: entry.name,
                            subscriptionURL: sourceURL
                        )
                        return MusicFreeSubscriptionElementOutcome(
                            index: index,
                            entry: entry,
                            prepared: prepared,
                            failureMessage: nil
                        )
                    } catch {
                        return MusicFreeSubscriptionElementOutcome(
                            index: index,
                            entry: entry,
                            prepared: nil,
                            failureMessage: error.localizedDescription
                        )
                    }
                }
            }
            var collected: [MusicFreeSubscriptionElementOutcome] = []
            for await outcome in group {
                collected.append(outcome)
            }
            return collected.sorted { $0.index < $1.index }
        }

        var resultEntries: [MusicFreeImportResultEntry] = []
        for outcome in outcomes {
            guard let prepared = outcome.prepared else {
                resultEntries.append(
                    MusicFreeImportResultEntry(
                        label: outcome.entry.label,
                        url: outcome.entry.resolvedURL?.absoluteString ?? outcome.entry.urlString,
                        name: outcome.entry.name,
                        version: outcome.entry.version,
                        succeeded: false,
                        message: outcome.failureMessage ?? String(localized: "导入失败")
                    )
                )
                continue
            }
            do {
                let committed = try await commit(prepared)
                resultEntries.append(
                    MusicFreeImportResultEntry(
                        label: outcome.entry.label,
                        url: outcome.entry.resolvedURL?.absoluteString,
                        name: outcome.entry.name ?? committed.record.displayName,
                        platform: committed.record.metadata.platform,
                        version: outcome.entry.version ?? committed.record.metadata.version,
                        succeeded: true,
                        replacedExisting: committed.replaced
                    )
                )
            } catch {
                prepared.runtime.dispose()
                resultEntries.append(
                    MusicFreeImportResultEntry(
                        label: outcome.entry.label,
                        url: outcome.entry.resolvedURL?.absoluteString,
                        name: outcome.entry.name,
                        version: outcome.entry.version,
                        succeeded: false,
                        message: error.localizedDescription
                    )
                )
            }
        }

        return MusicFreeSubscriptionImportResult(
            title: subscription.title ?? fallbackTitle,
            sourceURL: sourceURL,
            entries: resultEntries
        )
    }

    /// Downloads the plugin again from the URL it was originally imported from.
    /// The existing identifier, enabled state and import date are preserved; the
    /// previous runtime keeps serving requests until the replacement has
    /// downloaded, validated and initialized successfully.
    func refreshFromRemote(for id: UUID) async throws -> MusicFreeSourceRecord {
        guard let index = items.firstIndex(where: { $0.id == id }) else {
            throw MusicFreeSourceError.notFound
        }
        let item = items[index]
        guard let raw = item.record.sourceURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            throw MusicFreeSourceError.missingRemoteURL
        }
        let data = try await Self.fetchData(from: url, timeout: 30)
        let text = try Self.pluginText(from: data)
        let prepared = try await Self.prepareSource(
            text: text,
            sourceURL: url.absoluteString,
            subscriptionName: item.record.subscriptionName,
            subscriptionURL: item.record.subscriptionURL
        )
        do {
            return try await commit(prepared, replacingID: id).record
        } catch {
            prepared.runtime.dispose()
            throw error
        }
    }

    private func commit(
        _ prepared: MusicFreePreparedSource,
        replacingID: UUID? = nil
    ) async throws -> (record: MusicFreeSourceRecord, replaced: Bool) {
        let platform = prepared.manifest.platform
        var record = prepared.record
        var runtime = prepared.runtime

        var existingIndex: Int?
        if let replacingID {
            guard let target = items.firstIndex(where: { $0.id == replacingID }) else {
                runtime.dispose()
                throw MusicFreeSourceError.notFound
            }
            existingIndex = target
        } else {
            existingIndex = items.firstIndex(where: { $0.record.metadata.platform == platform })
        }

        if let existingIndex {
            let existing = items[existingIndex]
            // Cookies/tokens must survive re-import, replacement and refreshes
            // of the same plugin. Copy them before the replacement runtime is
            // initialized so it sees the values from its first evaluation.
            record.userVariables = existing.record.userVariables
            if existing.id != record.id || !record.userVariables.isEmpty {
                var adjusted = record
                adjusted.id = existing.id
                let replacement = MusicFreeScriptRuntime(record: adjusted)
                do {
                    _ = try await replacement.initialize()
                } catch {
                    replacement.dispose()
                    runtime.dispose()
                    throw error
                }
                runtime.dispose()
                runtime = replacement
                record = adjusted
            }
            record.id = existing.id
            record.enabled = existing.record.enabled
            record.addedAt = existing.record.addedAt
            if record.subscriptionName == nil {
                record.subscriptionName = existing.record.subscriptionName
            }
            if record.subscriptionURL == nil {
                record.subscriptionURL = existing.record.subscriptionURL
            }
            if record.sourceURL == nil {
                record.sourceURL = existing.record.sourceURL
            }

            initTokens.removeValue(forKey: existing.id)
            initTasks.removeValue(forKey: existing.id)?.cancel()
            runtimes[existing.id]?.dispose()
            runtimes[existing.id] = runtime
            items[existingIndex].record = record
            items[existingIndex].state = .ready
            items[existingIndex].lastError = nil
            items[existingIndex].lastPlaybackError = nil
            persist()
            return (record, true)
        }

        runtimes[record.id] = runtime
        items.append(MusicFreeSourceItem(record: record, state: .ready))
        persist()
        return (record, false)
    }

    // MARK: - Search

    func searchAll(query: String, limit: Int = 20) async -> MusicFreeSearchOutcome {
        await start()
        guard !Task.isCancelled else {
            return MusicFreeSearchOutcome(candidates: [], failures: [])
        }
        let snapshot = items.filter {
            $0.record.enabled && $0.state == .ready && $0.record.supportsMusicSearch
        }
        guard !snapshot.isEmpty else {
            return MusicFreeSearchOutcome(candidates: [], failures: [])
        }
        let perSourceLimit = max(1, limit)
        let runtimeSnapshot = runtimes

        let batches = await withTaskGroup(of: MusicFreeSearchBatch.self) { group in
            for (order, item) in snapshot.enumerated() {
                guard let runtime = runtimeSnapshot[item.id] else { continue }
                let record = item.record
                group.addTask {
                    await Self.searchOne(
                        runtime: runtime,
                        record: record,
                        query: query,
                        page: 1,
                        limit: perSourceLimit,
                        order: order
                    )
                }
            }
            var collected: [MusicFreeSearchBatch] = []
            for await batch in group {
                collected.append(batch)
            }
            return collected.sorted { $0.order < $1.order }
        }

        guard !Task.isCancelled else {
            return MusicFreeSearchOutcome(candidates: [], failures: [])
        }
        var candidates: [TrackCandidate] = []
        var failures: [SourceFailure] = []
        for batch in batches {
            candidates.append(contentsOf: batch.candidates)
            if let message = batch.errorMessage {
                failures.append(
                    SourceFailure(
                        sourceID: batch.sourceID,
                        sourceName: batch.sourceName,
                        message: message
                    )
                )
            }
        }
        return MusicFreeSearchOutcome(candidates: candidates, failures: failures)
    }

    nonisolated private static func searchOne(
        runtime: MusicFreeScriptRuntime,
        record: MusicFreeSourceRecord,
        query: String,
        page: Int,
        limit: Int,
        order: Int
    ) async -> MusicFreeSearchBatch {
        do {
            let candidates = try await searchCandidates(
                runtime: runtime,
                record: record,
                query: query,
                page: page,
                limit: limit
            )
            return MusicFreeSearchBatch(
                sourceID: record.registrySourceID,
                sourceName: record.displayName,
                order: order,
                candidates: candidates,
                errorMessage: nil
            )
        } catch is CancellationError {
            return MusicFreeSearchBatch(
                sourceID: record.registrySourceID,
                sourceName: record.displayName,
                order: order,
                candidates: [],
                errorMessage: nil
            )
        } catch {
            if Task.isCancelled {
                return MusicFreeSearchBatch(
                    sourceID: record.registrySourceID,
                    sourceName: record.displayName,
                    order: order,
                    candidates: [],
                    errorMessage: nil
                )
            }
            return MusicFreeSearchBatch(
                sourceID: record.registrySourceID,
                sourceName: record.displayName,
                order: order,
                candidates: [],
                errorMessage: error.localizedDescription
            )
        }
    }

    /// Runs the plugin search and, for a qishui plugin that returned nothing or
    /// failed, retries with the native Soda adapter. Non-empty plugin results
    /// are returned unchanged and are never supplemented or overridden.
    nonisolated private static func searchCandidates(
        runtime: MusicFreeScriptRuntime,
        record: MusicFreeSourceRecord,
        query: String,
        page: Int,
        limit: Int,
        timeout: TimeInterval = 25
    ) async throws -> [TrackCandidate] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let nativeFallback = SodaNative.isEligible(record)

        do {
            let arguments = try argumentsJSON([query, page, "music"])
            let json = try await runtime.invoke(
                method: "search",
                argumentsJSON: arguments,
                timeout: timeout
            )
            if Task.isCancelled { throw CancellationError() }
            let candidates = try searchCandidates(
                from: json,
                record: record,
                limit: limit
            )
            if !candidates.isEmpty || !nativeFallback {
                return candidates
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            guard nativeFallback else { throw error }
        }

        return try await nativeSearchCandidates(
            record: record,
            query: trimmed,
            page: page,
            limit: limit
        )
    }

    nonisolated private static func nativeSearchCandidates(
        record: MusicFreeSourceRecord,
        query: String,
        page: Int,
        limit: Int
    ) async throws -> [TrackCandidate] {
        let tracks = try await SodaNative.search(query: query, page: page, limit: limit)
        if Task.isCancelled { throw CancellationError() }
        let rawItems: [[String: Any]] = tracks.map { track in
            var item: [String: Any] = [
                "id": track.id,
                "title": track.title,
                "artist": track.artist,
                "platform": record.metadata.platform,
                "qualities": SodaNative.supportedQualityKeys
            ]
            if !track.album.isEmpty { item["album"] = track.album }
            if let artwork = track.artwork, !artwork.isEmpty {
                item["artwork"] = artwork
            }
            if let duration = track.duration, duration.isFinite, duration > 0 {
                item["duration"] = duration
            }
            return item
        }
        return searchCandidates(
            fromItems: rawItems,
            record: record,
            limit: limit
        )
    }

    nonisolated private static func searchCandidates(
        from json: String,
        record: MusicFreeSourceRecord,
        limit: Int
    ) throws -> [TrackCandidate] {
        guard let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            throw MusicFreeRuntimeError.invalidResult
        }
        var rawItems: [Any] = []
        if let dictionary = root as? [String: Any] {
            if let array = dictionary["data"] as? [Any] {
                rawItems = array
            }
        } else if let array = root as? [Any] {
            rawItems = array
        } else if root is NSNull {
            rawItems = []
        } else {
            throw MusicFreeRuntimeError.invalidResult
        }

        return searchCandidates(
            fromItems: rawItems,
            record: record,
            limit: limit
        )
    }

    nonisolated private static func searchCandidates(
        fromItems rawItems: [Any],
        record: MusicFreeSourceRecord,
        limit: Int
    ) -> [TrackCandidate] {
        var candidates: [TrackCandidate] = []
        var seenIDs: Set<String> = []
        for rawItem in rawItems {
            guard candidates.count < limit else { break }
            guard var item = rawItem as? [String: Any] else { continue }
            guard let id = scalarString(item["id"]),
                  !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            guard let title = (scalarString(item["title"]) ?? scalarString(item["name"]))?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                !title.isEmpty else {
                continue
            }
            guard seenIDs.insert(id).inserted else { continue }

            item["platform"] = record.metadata.platform
            guard let itemData = try? JSONSerialization.data(withJSONObject: item, options: []),
                  let itemJSON = String(data: itemData, encoding: .utf8) else {
                continue
            }

            let artist = scalarString(item["artist"])?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let album = scalarString(item["album"])?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            var artwork = scalarString(item["artwork"])?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let value = artwork, value.hasPrefix("//") {
                artwork = "https:" + value
            }
            if let value = artwork, value.isEmpty {
                artwork = nil
            }
            let duration = durationSeconds(item["duration"])
            let itemQualityKeys = MusicFreeQualityMapper.itemQualityKeys(from: item)
            let qualities = MusicFreeQualityMapper.availableQualities(
                itemQualityKeys: itemQualityKeys,
                pluginQualitys: record.qualitys
            )
            candidates.append(
                TrackCandidate(
                    sourceID: record.registrySourceID,
                    remoteID: id,
                    title: title,
                    artist: artist.isEmpty ? String(localized: "未知艺人") : artist,
                    album: album,
                    duration: duration,
                    coverURL: artwork,
                    qualities: qualities,
                    lx: nil,
                    musicFree: MusicFreeTrackPayload(scriptID: record.id, itemJSON: itemJSON)
                )
            )
        }
        return candidates
    }

    // MARK: - Stream resolution

    func resolve(
        payload: MusicFreeTrackPayload,
        quality: AudioQuality
    ) async throws -> ResolvedPlayback {
        try await resolve(
            payload: payload,
            quality: quality,
            requireEnabled: true,
            recordPlaybackState: true
        )
    }

    private func resolve(
        payload: MusicFreeTrackPayload,
        quality: AudioQuality,
        requireEnabled: Bool,
        recordPlaybackState: Bool
    ) async throws -> ResolvedPlayback {
        guard let index = items.firstIndex(where: { $0.id == payload.scriptID }) else {
            throw MusicFreeSourceError.unavailable(String(localized: "MusicFree 音源"))
        }
        let item = items[index]
        let name = item.displayName
        if requireEnabled {
            guard item.record.enabled else {
                throw MusicFreeSourceError.disabled(name)
            }
        }
        guard item.state == .ready, let runtime = runtimes[payload.scriptID] else {
            throw MusicFreeSourceError.notReady(name, item.lastErrorDescription)
        }
        guard let itemData = payload.itemJSON.data(using: .utf8),
              let itemValue = try? JSONSerialization.jsonObject(with: itemData, options: [.fragmentsAllowed]),
              let itemDictionary = itemValue as? [String: Any] else {
            throw MusicFreeSourceError.invalidItem
        }

        let nativeFallback = SodaNative.isEligible(item.record)
        let itemQualityKeys = MusicFreeQualityMapper.itemQualityKeys(from: itemDictionary)
        let availableQualities = item.record.qualitys + itemQualityKeys
        var rawQualities = MusicFreeQualityMapper.preferredRawQualities(
            for: quality,
            available: availableQualities
        )
        if rawQualities.isEmpty {
            if MusicFreeQualityMapper.hasRecognizedQuality(availableQualities) {
                // The plugin does not offer this tier. A qishui plugin still
                // gets the native Soda fallback below, which can serve its
                // best available AAC stream.
                if !nativeFallback {
                    throw MusicFreeSourceError.qualityUnavailable(name, quality)
                }
            } else {
                rawQualities = [MusicFreeQualityMapper.officialQuality(for: quality)]
            }
        }

        var methods = Set(item.record.methodNames)
        if methods.isEmpty {
            methods = ["getMediaSource"]
        }
        var lastError: String?

        for rawQuality in rawQualities {
            if Task.isCancelled { throw CancellationError() }
            if methods.contains("getMediaSource") {
                do {
                    let arguments = try Self.argumentsJSON([itemDictionary, rawQuality])
                    let json = try await runtime.invoke(
                        method: "getMediaSource",
                        argumentsJSON: arguments,
                        timeout: 20
                    )
                    if let media = try Self.parseMediaSource(json: json) {
                        let validation = await Self.validateMedia(
                            media,
                            quality: quality,
                            sourceName: name
                        )
                        if let playback = validation.playback {
                            if Task.isCancelled { throw CancellationError() }
                            if recordPlaybackState {
                                markPlaybackSuccess(scriptID: payload.scriptID)
                            }
                            return playback
                        }
                        lastError = validation.message
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    lastError = error.localizedDescription
                }
            }

            if let embedded = Self.embeddedMediaSource(from: itemDictionary, rawQuality: rawQuality) {
                let validation = await Self.validateMedia(embedded, quality: quality, sourceName: name)
                if let playback = validation.playback {
                    if Task.isCancelled { throw CancellationError() }
                    if recordPlaybackState {
                        markPlaybackSuccess(scriptID: payload.scriptID)
                    }
                    return playback
                }
                lastError = validation.message
            }
        }

        if let embedded = Self.topLevelMediaSource(from: itemDictionary) {
            let validation = await Self.validateMedia(embedded, quality: quality, sourceName: name)
            if let playback = validation.playback {
                if Task.isCancelled { throw CancellationError() }
                if recordPlaybackState {
                    markPlaybackSuccess(scriptID: payload.scriptID)
                }
                return playback
            }
            lastError = validation.message
        }

        // Only after every plugin-provided path has failed do we ask native
        // Soda for a stream. The returned quality reflects what Soda actually
        // serves, so lossless requests never masquerade as lossless.
        if nativeFallback, let trackID = Self.trackID(from: itemDictionary) {
            do {
                let stream = try await SodaNative.resolveStream(
                    trackID: trackID,
                    quality: quality
                )
                if Task.isCancelled { throw CancellationError() }
                let media = MusicFreeResolvedMedia(
                    urlString: stream.url.absoluteString,
                    headers: stream.headers
                )
                let validation = await Self.validateMedia(
                    media,
                    quality: stream.quality,
                    sourceName: name
                )
                if let playback = validation.playback {
                    if Task.isCancelled { throw CancellationError() }
                    if recordPlaybackState {
                        markPlaybackSuccess(scriptID: payload.scriptID)
                    }
                    return playback
                }
                lastError = validation.message
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                if recordPlaybackState {
                    markPlaybackFailure(
                        scriptID: payload.scriptID,
                        message: error.localizedDescription
                    )
                }
                // Keep the native error type (URLError / SodaNativeError) so the
                // health heuristics can classify timeouts and HTTP 5xx as
                // transient instead of definitively disabling the source.
                throw error
            }
        }

        if let lastError {
            if recordPlaybackState {
                markPlaybackFailure(scriptID: payload.scriptID, message: lastError)
            }
            throw MusicFreeSourceError.playbackFailed(name, lastError)
        }
        let message = String(localized: "没有返回可用的播放地址")
        if recordPlaybackState {
            markPlaybackFailure(scriptID: payload.scriptID, message: message)
        }
        throw MusicFreeSourceError.noMediaSource(name)
    }

    // MARK: - Source health probe

    /// Probes one plugin through its real search + getMediaSource path. A
    /// plugin that does not declare music search is reported as unsupported
    /// instead of being disabled, and transient network errors are kept
    /// separate from definitive failures.
    func probe(
        sourceID: UUID,
        query: String,
        timeout: TimeInterval = 35
    ) async -> SourceProbeOutcome {
        guard let startIndex = items.firstIndex(where: { $0.id == sourceID }) else {
            return .unhealthy(String(localized: "未找到该 MusicFree 音源"))
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .unhealthy(String(localized: "检测关键词为空"))
        }
        let deadline = Date().addingTimeInterval(max(1, timeout))

        // Explicit per-source checks may run while the plugin is disabled, so
        // initialize it here when normal app startup has not done so yet.
        if items[startIndex].state == .idle {
            beginInitialization(for: sourceID)
        }
        if let task = initTasks[sourceID] {
            await task.value
        }
        if Task.isCancelled { return .cancelled }
        guard let index = items.firstIndex(where: { $0.id == sourceID }) else {
            return .unhealthy(String(localized: "未找到该 MusicFree 音源"))
        }
        let item = items[index]
        if case .failed(let message) = item.state {
            return .unhealthy(String(localized: "初始化失败：\(message)"))
        }
        if item.state == .initializing {
            return .transientFailure(String(localized: "音源尚未完成初始化"))
        }
        guard item.state == .ready, let runtime = runtimes[sourceID] else {
            return .transientFailure(String(localized: "音源尚未完成初始化"))
        }
        guard item.record.supportsMusicSearch else {
            return .unsupported(
                String(localized: "该插件未声明支持音乐搜索，无法通过搜索检测")
            )
        }

        let candidates: [TrackCandidate]
        do {
            candidates = try await Self.searchCandidates(
                runtime: runtime,
                record: item.record,
                query: trimmed,
                page: 1,
                limit: 3,
                timeout: 20
            )
        } catch is CancellationError {
            return .cancelled
        } catch {
            if Task.isCancelled { return .cancelled }
            return SourceProbeHeuristics.outcome(for: error)
        }
        if Task.isCancelled { return .cancelled }
        guard !candidates.isEmpty else {
            return .unhealthy(String(localized: "搜索「\(trimmed)」没有返回结果"))
        }

        var sawTransient = false
        var lastMessage: String?
        for candidate in candidates.prefix(2) {
            guard let payload = candidate.musicFree else { continue }
            let available = qualities(for: payload)
            let tiers = (available.isEmpty ? AudioQuality.allCases : available).sorted(by: <)
            for quality in tiers {
                if Task.isCancelled { return .cancelled }
                if Date() >= deadline {
                    return .transientFailure(
                        lastMessage ?? String(localized: "音源检测超时")
                    )
                }
                do {
                    _ = try await resolve(
                        payload: payload,
                        quality: quality,
                        requireEnabled: false,
                        recordPlaybackState: false
                    )
                    if Task.isCancelled { return .cancelled }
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
        if sawTransient {
            return .transientFailure(lastMessage)
        }
        return .unhealthy(
            lastMessage ?? String(localized: "没有返回可用的播放地址")
        )
    }

    private func markPlaybackSuccess(scriptID: UUID) {
        guard let index = items.firstIndex(where: { $0.id == scriptID }),
              items[index].lastPlaybackError != nil else { return }
        items[index].lastPlaybackError = nil
    }

    private func markPlaybackFailure(scriptID: UUID, message: String) {
        guard let index = items.firstIndex(where: { $0.id == scriptID }) else { return }
        items[index].lastPlaybackError = message
    }

    // MARK: - Lyrics

    func lyrics(for payload: MusicFreeTrackPayload) async -> ParsedLyrics? {
        guard let item = items.first(where: { $0.id == payload.scriptID }),
              item.record.enabled,
              item.state == .ready else {
            return nil
        }
        guard let itemData = payload.itemJSON.data(using: .utf8),
              let itemValue = try? JSONSerialization.jsonObject(with: itemData, options: [.fragmentsAllowed]),
              let itemDictionary = itemValue as? [String: Any] else {
            return nil
        }

        let supportsLyric = item.record.methodNames.isEmpty
            || item.record.methodNames.contains("getLyric")
        if supportsLyric, let runtime = runtimes[payload.scriptID] {
            do {
                let arguments = try Self.argumentsJSON([itemDictionary])
                let json = try await runtime.invoke(
                    method: "getLyric",
                    argumentsJSON: arguments,
                    timeout: 12
                )
                if let parsed = Self.parseLyrics(json: json), !parsed.isEmpty {
                    return parsed
                }
            } catch is CancellationError {
                return nil
            } catch {
                // Fall through to the native Soda lyric endpoint below.
            }
            if Task.isCancelled { return nil }
        }

        guard SodaNative.isEligible(item.record),
              let trackID = Self.trackID(from: itemDictionary) else {
            return nil
        }
        do {
            guard let native = try await SodaNative.lyrics(trackID: trackID) else {
                return nil
            }
            let parsed = LyricParser.parse(
                lrc: native.lrc,
                translation: native.translation
            )
            return parsed.isEmpty ? nil : parsed
        } catch is CancellationError {
            return nil
        } catch {
            return nil
        }
    }

    // MARK: - Protocol parsing helpers

    nonisolated private static func argumentsJSON(_ arguments: [Any]) throws -> String {
        guard JSONSerialization.isValidJSONObject(arguments) else {
            throw MusicFreeRuntimeError.invalidResult
        }
        let data = try JSONSerialization.data(withJSONObject: arguments, options: [])
        guard let string = String(data: data, encoding: .utf8) else {
            throw MusicFreeRuntimeError.invalidResult
        }
        return string
    }

    nonisolated private static func scalarString(_ value: Any?) -> String? {
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    nonisolated private static func durationSeconds(_ value: Any?) -> TimeInterval? {
        let raw: Double?
        if let number = value as? NSNumber {
            raw = number.doubleValue
        } else if let string = value as? String {
            raw = Double(string)
        } else {
            raw = nil
        }
        guard let raw, raw.isFinite, raw > 0 else { return nil }
        // MusicFree's protocol uses seconds. Some plugins multiply by 1000;
        // values that clearly represent more than a day are treated as ms.
        let seconds = raw > 86_400 ? raw / 1000.0 : raw
        return seconds
    }

    nonisolated private static func trackID(from item: [String: Any]) -> String? {
        guard let id = scalarString(item["id"])?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !id.isEmpty else {
            return nil
        }
        return id
    }

    private static func mediaSource(
        from dictionary: [String: Any]
    ) -> MusicFreeResolvedMedia? {
        guard let rawURL = dictionary["url"] as? String else { return nil }
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var headers: [String: String] = [:]
        if let rawHeaders = dictionary["headers"] as? [String: Any] {
            for (key, value) in rawHeaders {
                if let array = value as? [Any] {
                    headers[key] = array.map { scalarString($0) ?? String(describing: $0) }
                        .joined(separator: ", ")
                } else if let string = scalarString(value) {
                    headers[key] = string
                }
            }
        }
        if let userAgent = dictionary["userAgent"] as? String, !userAgent.isEmpty {
            let hasUserAgent = headers.contains { key, _ in
                key.caseInsensitiveCompare("User-Agent") == .orderedSame
            }
            if !hasUserAgent {
                headers["User-Agent"] = userAgent
            }
        }
        return MusicFreeResolvedMedia(urlString: trimmed, headers: headers)
    }

    private static func parseMediaSource(json: String) throws -> MusicFreeResolvedMedia? {
        guard let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            throw MusicFreeRuntimeError.invalidResult
        }
        if root is NSNull { return nil }
        if let string = root as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : MusicFreeResolvedMedia(urlString: trimmed, headers: [:])
        }
        if let dictionary = root as? [String: Any] {
            return mediaSource(from: dictionary)
        }
        throw MusicFreeRuntimeError.invalidResult
    }

    private static func embeddedMediaSource(
        from item: [String: Any],
        rawQuality: String
    ) -> MusicFreeResolvedMedia? {
        let wanted = rawQuality.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let source = item["source"] as? [String: Any],
           let value = source.first(where: { $0.key.lowercased() == wanted })?.value,
           let dictionary = value as? [String: Any],
           let media = mediaSource(from: dictionary) {
            return media
        }
        if let qualities = item["qualities"] as? [String: Any],
           let value = qualities.first(where: { $0.key.lowercased() == wanted })?.value,
           let dictionary = value as? [String: Any],
           let url = dictionary["url"] as? String,
           !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var withURL = dictionary
            withURL["url"] = url
            return mediaSource(from: withURL)
        }
        return nil
    }

    private static func topLevelMediaSource(from item: [String: Any]) -> MusicFreeResolvedMedia? {
        guard let url = item["url"] as? String,
              !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return mediaSource(from: item)
    }

    private static func validateMedia(
        _ media: MusicFreeResolvedMedia,
        quality: AudioQuality,
        sourceName: String
    ) async -> (playback: ResolvedPlayback?, message: String?) {
        let trimmed = media.urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return (nil, String(localized: "插件返回的播放地址无效"))
        }
        let validation = await PlaybackStreamValidator.shared.validate(
            url: url,
            headers: media.headers
        )
        guard validation.isPlayable else {
            return (nil, validation.error.localizedDescription)
        }
        return (
            ResolvedPlayback(
                url: url,
                quality: quality,
                sourceName: sourceName,
                headers: media.headers
            ),
            nil
        )
    }

    private static func parseLyrics(json: String) -> ParsedLyrics? {
        guard let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return nil
        }
        if root is NSNull { return nil }
        if let raw = root as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let parsed = LyricParser.parse(lrc: raw, translation: nil)
            return parsed.isEmpty ? nil : parsed
        }
        guard let dictionary = root as? [String: Any] else { return nil }
        let translation = (dictionary["translation"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let raw = dictionary["rawLrc"] as? String,
           !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let parsed = LyricParser.parse(
                lrc: raw,
                translation: (translation?.isEmpty == false) ? translation : nil
            )
            return parsed.isEmpty ? nil : parsed
        }
        if let lines = dictionary["lines"] as? [Any],
           let parsed = lyricsFromStructuredLines(lines, topLevelTranslation: translation) {
            return parsed.isEmpty ? nil : parsed
        }
        return nil
    }

    private static func lyricsFromStructuredLines(
        _ lines: [Any],
        topLevelTranslation: String?
    ) -> ParsedLyrics? {
        struct StructuredLine {
            let startMilliseconds: Double
            let original: String
            let translation: String?
        }
        var entries: [StructuredLine] = []
        for raw in lines {
            guard let dictionary = raw as? [String: Any],
                  let start = JSONTraversal.double(dictionary["start"]),
                  start.isFinite, start >= 0 else {
                continue
            }
            let original = lyricText(dictionary["original"])
            guard !original.isEmpty else { continue }
            let translationText = lyricText(dictionary["translation"])
            entries.append(
                StructuredLine(
                    startMilliseconds: start,
                    original: original,
                    translation: translationText.isEmpty ? nil : translationText
                )
            )
        }
        guard !entries.isEmpty else { return nil }
        entries.sort { $0.startMilliseconds < $1.startMilliseconds }

        var lrc = ""
        var translationLRC = ""
        for entry in entries {
            let timestamp = lrcTimestamp(milliseconds: entry.startMilliseconds)
            lrc += timestamp + entry.original + "\n"
            if let translation = entry.translation {
                translationLRC += timestamp + translation + "\n"
            }
        }
        let effectiveTranslation: String?
        if !translationLRC.isEmpty {
            effectiveTranslation = translationLRC
        } else {
            effectiveTranslation = topLevelTranslation?.isEmpty == false ? topLevelTranslation : nil
        }
        return LyricParser.parse(lrc: lrc, translation: effectiveTranslation)
    }

    private static func lyricText(_ value: Any?) -> String {
        if let string = value as? String {
            return string.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let segments = value as? [Any] {
            var text = ""
            for segment in segments {
                if let string = segment as? String {
                    text += string
                } else if let dictionary = segment as? [String: Any],
                          let piece = dictionary["text"] as? String {
                    text += piece
                }
            }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    private static func lrcTimestamp(milliseconds: Double) -> String {
        let centiseconds = max(0, Int((milliseconds / 10.0).rounded()))
        let minutes = centiseconds / 6000
        let seconds = (centiseconds % 6000) / 100
        let remainder = centiseconds % 100
        return String(format: "[%02d:%02d.%02d]", minutes, seconds, remainder)
    }

    // MARK: - Download / validation helpers

    nonisolated private static func fetchData(
        from url: URL,
        timeout: TimeInterval
    ) async throws -> Data {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            throw MusicFreeImportError.invalidURL
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("RoyMMusic-MusicFree-Importer", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw MusicFreeImportError.downloadFailed(String(localized: "无效的响应"))
            }
            guard (200..<300).contains(http.statusCode) else {
                throw MusicFreeImportError.downloadFailed("HTTP \(http.statusCode)")
            }
            return data
        } catch let error as MusicFreeImportError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw MusicFreeImportError.downloadFailed(error.localizedDescription)
        }
    }

    nonisolated private static func pluginText(from data: Data) throws -> String {
        guard data.count <= maxScriptBytes else {
            throw MusicFreeImportError.tooLarge
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw MusicFreeImportError.invalidText
        }
        return text
    }

    nonisolated private static func validateScriptText(_ text: String) throws {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = trimmed.unicodeScalars.first, first.value == 0xFEFF {
            trimmed.removeFirst()
        }
        guard !trimmed.isEmpty else {
            throw MusicFreeImportError.emptyScript
        }
        guard text.utf8.count <= maxScriptBytes else {
            throw MusicFreeImportError.tooLarge
        }
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            if let data = trimmed.data(using: .utf8),
               (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) != nil {
                throw MusicFreeImportError.looksLikeSubscription
            }
        }
        if trimmed.hasPrefix("<") {
            throw MusicFreeImportError.looksLikeHTML
        }
    }

    nonisolated private static func prepareSource(
        text: String,
        sourceURL: String?,
        subscriptionName: String?,
        subscriptionURL: String?
    ) async throws -> MusicFreePreparedSource {
        try validateScriptText(text)
        let id = UUID()
        let provisional = MusicFreeSourceRecord(
            id: id,
            metadata: MusicFreeSourceMetadata(platform: ""),
            rawScript: text,
            sourceURL: sourceURL,
            enabled: true,
            addedAt: Date(),
            subscriptionName: subscriptionName,
            subscriptionURL: subscriptionURL
        )
        let runtime = MusicFreeScriptRuntime(record: provisional)
        do {
            let manifest = try await runtime.initialize()
            let record = MusicFreeSourceRecord(
                id: id,
                metadata: manifest.metadata,
                rawScript: text,
                sourceURL: sourceURL,
                enabled: true,
                addedAt: Date(),
                supportedSearchTypes: manifest.supportedSearchTypes,
                qualitys: manifest.qualitys,
                methodNames: manifest.methodNames,
                userVariableDescriptors: manifest.userVariables,
                subscriptionName: subscriptionName,
                subscriptionURL: subscriptionURL
            )
            return MusicFreePreparedSource(record: record, manifest: manifest, runtime: runtime)
        } catch {
            runtime.dispose()
            throw error
        }
    }
}

// MARK: - Supporting types

private struct MusicFreeSearchBatch: Sendable {
    let sourceID: String
    let sourceName: String
    let order: Int
    let candidates: [TrackCandidate]
    let errorMessage: String?
}

private struct MusicFreeResolvedMedia: Sendable {
    let urlString: String
    let headers: [String: String]
}

private struct MusicFreePreparedSource: @unchecked Sendable {
    let record: MusicFreeSourceRecord
    let manifest: MusicFreePluginManifest
    let runtime: MusicFreeScriptRuntime
}

private struct MusicFreeSubscriptionElementOutcome: @unchecked Sendable {
    let index: Int
    let entry: MusicFreeSubscriptionEntry
    let prepared: MusicFreePreparedSource?
    let failureMessage: String?
}
