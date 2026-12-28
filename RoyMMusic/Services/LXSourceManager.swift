import Foundation
import Combine

enum LXScriptState: Equatable {
    case idle
    case initializing
    case ready
    case failed(String)
}

struct LXScriptItem: Identifiable {
    var record: LXScriptRecord
    var state: LXScriptState = .idle
    var declarations: [LXPlatform: LXDeclaredSource] = [:]
    var lastPlaybackError: String?
    /// Result of the most recent initialization in this process. Disk records
    /// intentionally keep their existing shape; this is refreshed whenever a
    /// script is initialized or initialized by an import.
    var lastInitialization: LXScriptInitializationResult?
    /// True while an explicit refresh from the record's remote URL is in
    /// flight. The previous record, declarations and runtime stay in use until
    /// the replacement has been downloaded, validated and initialized.
    var isRefreshing = false
    /// Last failed refresh of a source that is still running its previous
    /// configuration. Not persisted; cleared when a later refresh succeeds.
    var lastRefreshFailure: String?
    /// True while the manual metadata-only update check is in flight. The
    /// installed record, declarations and runtime are never touched by a check.
    var isCheckingForUpdates = false
    /// Result of the most recent completed manual update check. Transient: it
    /// is cleared after a successful update, replacement or re-check, and is
    /// deliberately not written to disk so a relaunch never shows a stale
    /// "update available" result without the user asking for a check.
    var updateCheck: LXScriptUpdateCheck?
    /// Failure of the most recent update check, shown with a retry action until
    /// a later check succeeds or another check starts.
    var updateCheckFailure: String?

    var id: UUID { record.id }

    /// The HTTP(S) address a remote source can be refreshed from. Scripts
    /// imported from a file or the clipboard have no such URL.
    var remoteSourceURL: URL? {
        guard let raw = record.sourceURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return url
    }

    var isRemoteSource: Bool { remoteSourceURL != nil }

    var supportedPlatformSupports: [LXScriptPlatformSupport] {
        LXPlatform.allCases.compactMap { platform in
            guard let declaration = declarations[platform], declaration.supportsMusicURL else {
                return nil
            }
            return LXScriptPlatformSupport(
                platform: platform,
                name: declaration.name,
                qualities: declaration.qualities
            )
        }
    }

    var supportedPlatforms: [LXPlatform] {
        supportedPlatformSupports.map { $0.platform }
    }

    var scriptByteCount: Int {
        record.rawScript.utf8.count
    }

    var scriptSizeLabel: String {
        Int64(scriptByteCount).lxByteCount
    }
}

struct LXSourceSearchOutcome: Sendable {
    let candidates: [TrackCandidate]
    let failures: [SourceFailure]
}

struct LXScriptPlatformSupport: Identifiable, Hashable {
    let platform: LXPlatform
    let name: String?
    let qualities: [AudioQuality]

    var id: LXPlatform { platform }

    var qualityLabel: String {
        qualities.map { $0.shortLabel }.joined(separator: "/")
    }
}

struct LXScriptInitializationResult: Equatable {
    let date: Date
    let succeeded: Bool
    let message: String?
}

/// How a remote script's declared version compares with the installed one.
enum LXScriptVersionRelation: Equatable {
    case newer
    case same
    case older
}

/// Result of a metadata-only check against a remote source. It intentionally
/// does not hold the downloaded script: checking never changes the installed
/// record or runtime, and applying still downloads, validates and initializes
/// the script before swapping it in.
struct LXScriptUpdateCheck: Equatable {
    let checkedAt: Date
    let latestMetadata: LXScriptMetadata
    let latestScriptByteCount: Int
    let versionRelation: LXScriptVersionRelation
    let nameChanged: Bool
    let scriptChanged: Bool

    /// A differing version is an update candidate. With an equivalent declared
    /// version, changed raw script bytes (or a renamed script) still offer a
    /// refresh, so content-only updates are not missed. A remote version that
    /// compares lower than the installed one is never advertised as available.
    var isUpdateAvailable: Bool {
        switch versionRelation {
        case .newer:
            return true
        case .same:
            return nameChanged || scriptChanged
        case .older:
            return false
        }
    }

    var latestScriptSizeLabel: String {
        Int64(latestScriptByteCount).lxByteCount
    }
}

/// Everything the importer needs to show a confirmation step before a JS
/// source is committed. Producing a preview validates the script and runs it
/// in a throwaway runtime; nothing is saved or enabled until confirmation.
struct LXScriptImportPreview: Identifiable {
    let id = UUID()
    let metadata: LXScriptMetadata
    let scriptByteCount: Int
    let sourceLabel: String
    let sourceURL: String?
    let rawScript: String
    let platforms: [LXScriptPlatformSupport]
    let warnings: [String]
    let replacesExistingScript: Bool

    var scriptSizeLabel: String {
        Int64(scriptByteCount).lxByteCount
    }

    var platformSummary: String {
        guard !platforms.isEmpty else { return String(localized: "未声明可用平台") }
        return platforms
            .map { "\($0.platform.shortTitle)（\($0.qualityLabel)）" }
            .joined(separator: "、")
    }
}

struct LXScriptImportRequest: Identifiable {
    let id = UUID()
    let label: String
    let text: String
    let sourceURL: String?
}

struct LXScriptBatchImportSummary {
    struct Entry: Identifiable {
        let id = UUID()
        let label: String
        let name: String?
        let version: String?
        let succeeded: Bool
        let message: String?
    }

    let entries: [Entry]

    var succeededCount: Int {
        entries.filter { $0.succeeded }.count
    }

    var failedCount: Int {
        entries.count - succeededCount
    }
}

enum LXImportError: LocalizedError {
    case invalidURL
    case downloadFailed(String)
    case tooLarge
    case invalidText
    case emptyScript
    case looksLikeJSON
    case missingMetadata

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return String(localized: "请输入有效的 http 或 https 链接")
        case .downloadFailed(let message):
            return String(localized: "下载脚本失败：\(message)")
        case .tooLarge:
            return String(localized: "脚本文件过大（最多 2 MB）")
        case .invalidText:
            return String(localized: "脚本不是有效的 UTF-8 文本")
        case .emptyScript:
            return String(localized: "脚本内容为空")
        case .looksLikeJSON:
            return String(
                localized: "这看起来是 JSON 音源。JSON 音源请使用「添加 JSON 音源」导入。"
            )
        case .missingMetadata:
            return String(localized: "未找到洛雪自定义源元数据（@name 等）")
        }
    }
}

enum LXSourceRefreshError: LocalizedError {
    case notFound
    case missingRemoteURL
    case alreadyInProgress
    case duplicateName(String)

    var errorDescription: String? {
        switch self {
        case .notFound:
            return String(localized: "未找到该 JS 音源")
        case .missingRemoteURL:
            return String(localized: "该 JS 音源没有可用的远程链接，无法重新获取配置")
        case .alreadyInProgress:
            return String(localized: "该 JS 音源正在更新、检查或初始化，请稍候")
        case .duplicateName(let name):
            return String(localized: "已存在同名 JS 音源「\(name)」，无法更新")
        }
    }
}

enum LXSourceUpdateCheckError: LocalizedError {
    case notFound
    case missingRemoteURL
    case alreadyInProgress

    var errorDescription: String? {
        switch self {
        case .notFound:
            return String(localized: "未找到该 JS 音源")
        case .missingRemoteURL:
            return String(localized: "该 JS 音源没有可用的远程链接，无法检查更新")
        case .alreadyInProgress:
            return String(localized: "该 JS 音源正在更新、检查或初始化，请稍候")
        }
    }
}

/// Owns imported LX Music JavaScript custom sources, their transient runtimes
/// and the bridge between built-in platform search and those scripts.
@MainActor
final class LXSourceManager: ObservableObject {
    @Published private(set) var items: [LXScriptItem] = []

    private var runtimes: [UUID: LXScriptRuntime] = [:]
    private var initTasks: [UUID: Task<Void, Never>] = [:]
    private var initTokens: [UUID: UUID] = [:]
    /// Identifies the in-flight remote refresh for an item so a deleted or
    /// replaced item cannot be overwritten by a late download.
    private var refreshTokens: [UUID: UUID] = [:]
    /// Identifies the in-flight metadata-only update check so a late result
    /// cannot land on a deleted, replaced or already-updated item.
    private var checkTokens: [UUID: UUID] = [:]

    nonisolated static let maxScriptBytes = 2_000_000

    init() {
        if let records = DiskStore.load([LXScriptRecord].self, from: "lx-sources.json") {
            items = records.map { LXScriptItem(record: $0) }
        }
    }

    // MARK: - Availability

    func qualities(for platform: LXPlatform) -> [AudioQuality] {
        var found: Set<AudioQuality> = []
        for item in items where item.record.enabled && item.state == .ready {
            guard let declaration = item.declarations[platform], declaration.supportsMusicURL else {
                continue
            }
            found.formUnion(declaration.qualities)
        }
        return AudioQuality.allCases.filter { found.contains($0) }
    }

    var availablePlatforms: [LXPlatform] {
        LXPlatform.allCases.filter { !qualities(for: $0).isEmpty }
    }

    var platformQualityMap: [LXPlatform: [AudioQuality]] {
        Dictionary(uniqueKeysWithValues: availablePlatforms.map { ($0, qualities(for: $0)) })
    }

    var enabledScriptCount: Int {
        items.filter { $0.record.enabled }.count
    }

    func isEnabled(_ id: UUID) -> Bool {
        items.first(where: { $0.id == id })?.record.enabled ?? false
    }

    var scriptCount: Int {
        items.count
    }

    // MARK: - Loading and lifecycle

    func start() async {
        let enabledIDs = items.filter { $0.record.enabled }.map { $0.id }
        for id in enabledIDs {
            beginInitialization(for: id)
        }
        await waitForInitialization(of: enabledIDs)
    }

    func reset() {
        initTasks.values.forEach { $0.cancel() }
        initTasks.removeAll()
        initTokens.removeAll()
        refreshTokens.removeAll()
        checkTokens.removeAll()
        runtimes.values.forEach { $0.dispose() }
        runtimes.removeAll()
        items.removeAll()
        DiskStore.remove("lx-sources.json")
    }

    // MARK: - Editing

    func setEnabled(_ enabled: Bool, for id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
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

    func retryInitialization(for id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        guard initTasks[id] == nil, !items[index].isRefreshing else { return }
        discardRuntime(for: id)
        items[index].state = .idle
        items[index].declarations = [:]
        items[index].lastPlaybackError = nil
        items[index].lastRefreshFailure = nil
        if items[index].record.enabled {
            beginInitialization(for: id)
        }
    }

    /// Re-downloads the source's script from its original remote URL and
    /// swaps in the result only after the new script has been validated and
    /// initialized successfully in a fresh runtime.
    ///
    /// The existing item keeps its identity, list position, enabled flag,
    /// import date and source URL. Metadata, script text, declarations and
    /// `lastInitialization` are replaced atomically on success. If anything
    /// fails, a working runtime/record/declarations are left untouched and
    /// the failure is recorded for the UI; nothing is written to disk.
    @discardableResult
    func refreshFromRemote(for id: UUID) async throws -> LXScriptRecord {
        guard let startIndex = items.firstIndex(where: { $0.id == id }) else {
            throw LXSourceRefreshError.notFound
        }
        guard !items[startIndex].isRefreshing,
              initTasks[id] == nil,
              !items[startIndex].isCheckingForUpdates,
              checkTokens[id] == nil else {
            throw LXSourceRefreshError.alreadyInProgress
        }
        guard let url = items[startIndex].remoteSourceURL else {
            throw LXSourceRefreshError.missingRemoteURL
        }

        let token = UUID()
        refreshTokens[id] = token
        items[startIndex].isRefreshing = true
        items[startIndex].lastRefreshFailure = nil

        do {
            let text = try await downloadScript(from: url)
            try Task.checkCancellation()

            let validated = try Self.validateScript(text)
            let metadata = validated.metadata
            guard let validatedIndex = items.firstIndex(where: { $0.id == id }),
                  refreshTokens[id] == token else {
                throw CancellationError()
            }
            guard !items.contains(where: {
                $0.id != id && $0.record.metadata.name == metadata.name
            }) else {
                throw LXSourceRefreshError.duplicateName(metadata.name)
            }

            let existing = items[validatedIndex].record
            var record = LXScriptRecord(
                metadata: metadata,
                rawScript: text,
                enabled: existing.enabled,
                addedAt: existing.addedAt,
                sourceURL: existing.sourceURL
            )
            record.id = existing.id

            let runtime = LXScriptRuntime(record: record)
            let declarations: [LXPlatform: LXDeclaredSource]
            do {
                declarations = try await runtime.initialize()
                try Task.checkCancellation()
            } catch {
                runtime.dispose()
                throw error
            }

            guard let finishIndex = items.firstIndex(where: { $0.id == id }),
                  refreshTokens[id] == token else {
                runtime.dispose()
                throw CancellationError()
            }

            // Read the current record again so a toggle or another preserved
            // field changed while the download was running wins over the
            // snapshot captured above.
            let preserved = items[finishIndex].record
            record.enabled = preserved.enabled
            record.addedAt = preserved.addedAt
            record.sourceURL = preserved.sourceURL

            discardRuntime(for: id)
            runtimes[id] = runtime
            items[finishIndex].record = record
            items[finishIndex].state = .ready
            items[finishIndex].declarations = declarations
            items[finishIndex].lastPlaybackError = nil
            items[finishIndex].lastInitialization = LXScriptInitializationResult(
                date: Date(),
                succeeded: true,
                message: nil
            )
            items[finishIndex].isRefreshing = false
            items[finishIndex].lastRefreshFailure = nil
            items[finishIndex].isCheckingForUpdates = false
            items[finishIndex].updateCheck = nil
            items[finishIndex].updateCheckFailure = nil
            refreshTokens.removeValue(forKey: id)
            persist()
            return record
        } catch {
            let wasCancelled = error is CancellationError || Task.isCancelled
            // If the item was deleted or replaced, ignore this late result so
            // the UI does not report a failure for an item that is gone.
            guard let index = items.firstIndex(where: { $0.id == id }),
                  refreshTokens[id] == token else {
                throw CancellationError()
            }
            refreshTokens.removeValue(forKey: id)
            items[index].isRefreshing = false
            if wasCancelled {
                // A cancelled task leaves the saved record and runtime alone.
            } else if items[index].state == .ready {
                // Keep the working source and its last successful
                // initialization; only surface the failed update.
                items[index].lastRefreshFailure = error.localizedDescription
            } else {
                // There was no working runtime to protect, so the item
                // reports the update failure directly.
                items[index].state = .failed(error.localizedDescription)
                items[index].declarations = [:]
                items[index].lastPlaybackError = nil
                items[index].lastRefreshFailure = nil
                items[index].lastInitialization = LXScriptInitializationResult(
                    date: Date(),
                    succeeded: false,
                    message: error.localizedDescription
                )
            }
            if wasCancelled {
                throw CancellationError()
            }
            throw error
        }
    }

    /// Downloads and validates a remote script's metadata without initializing
    /// it or replacing anything. The result is stored on the item so the UI can
    /// show the installed versus latest version, offer "update and
    /// reinitialize", or retry a failed check. A remote version that compares
    /// older than the installed one is reported as up to date.
    @discardableResult
    func checkForRemoteUpdate(for id: UUID) async throws -> LXScriptUpdateCheck {
        guard let startIndex = items.firstIndex(where: { $0.id == id }) else {
            throw LXSourceUpdateCheckError.notFound
        }
        guard !items[startIndex].isCheckingForUpdates,
              checkTokens[id] == nil else {
            throw LXSourceUpdateCheckError.alreadyInProgress
        }
        guard !items[startIndex].isRefreshing,
              initTasks[id] == nil else {
            throw LXSourceUpdateCheckError.alreadyInProgress
        }
        guard let url = items[startIndex].remoteSourceURL else {
            throw LXSourceUpdateCheckError.missingRemoteURL
        }

        let token = UUID()
        checkTokens[id] = token
        items[startIndex].isCheckingForUpdates = true
        // A re-check replaces the previous verdict, so drop any stale
        // "update available" badge while the new request is running.
        items[startIndex].updateCheck = nil
        items[startIndex].updateCheckFailure = nil

        do {
            let text = try await downloadScript(from: url)
            try Task.checkCancellation()
            let validated = try Self.validateScript(text)

            guard let currentIndex = items.firstIndex(where: { $0.id == id }),
                  checkTokens[id] == token else {
                throw CancellationError()
            }
            let current = items[currentIndex].record
            let check = LXScriptUpdateCheck(
                checkedAt: Date(),
                latestMetadata: validated.metadata,
                latestScriptByteCount: validated.byteCount,
                versionRelation: Self.versionRelation(
                    remote: validated.metadata.version,
                    local: current.metadata.version
                ),
                nameChanged: validated.metadata.name != current.metadata.name,
                scriptChanged: LXCrypto.md5Hex(text) != LXCrypto.md5Hex(current.rawScript)
            )

            checkTokens.removeValue(forKey: id)
            items[currentIndex].isCheckingForUpdates = false
            items[currentIndex].updateCheck = check
            items[currentIndex].updateCheckFailure = nil
            return check
        } catch {
            let wasCancelled = error is CancellationError || Task.isCancelled
            // If the item was deleted or replaced, drop the late result.
            guard let failedIndex = items.firstIndex(where: { $0.id == id }),
                  checkTokens[id] == token else {
                throw CancellationError()
            }
            checkTokens.removeValue(forKey: id)
            items[failedIndex].isCheckingForUpdates = false
            if !wasCancelled {
                // A failed re-check must not leave a stale "update available"
                // badge behind; the message is kept for the retry action.
                items[failedIndex].updateCheck = nil
                items[failedIndex].updateCheckFailure = error.localizedDescription
            }
            if wasCancelled {
                throw CancellationError()
            }
            throw error
        }
    }

    func delete(_ id: UUID) {
        delete(ids: [id])
    }

    /// Deletes every selected script, cancelling initialization/refresh work,
    /// disposing its runtime and persisting the remaining list once.
    func delete<S: Sequence>(ids: S) where S.Element == UUID {
        let wanted = Set(ids)
        guard !wanted.isEmpty else { return }
        let removedIDs = items.map(\.id).filter { wanted.contains($0) }
        guard !removedIDs.isEmpty else { return }
        for id in removedIDs {
            refreshTokens.removeValue(forKey: id)
            checkTokens.removeValue(forKey: id)
            discardRuntime(for: id)
        }
        items.removeAll { wanted.contains($0.id) }
        persist()
    }

    func move(_ id: UUID, by offset: Int) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let destination = index + offset
        guard items.indices.contains(destination) else { return }
        items.swapAt(index, destination)
        persist()
    }

    /// Moves a source to the very top of the playback-resolution priority
    /// order, keeping its runtime and configuration intact.
    func moveToTop(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }), index > 0 else { return }
        let item = items.remove(at: index)
        items.insert(item, at: 0)
        persist()
    }

    private func discardRuntime(for id: UUID) {
        initTasks[id]?.cancel()
        initTasks.removeValue(forKey: id)
        initTokens.removeValue(forKey: id)
        runtimes.removeValue(forKey: id)?.dispose()
    }

    private func beginInitialization(for id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }),
              items[index].state == .idle,
              !items[index].isRefreshing,
              initTasks[id] == nil else { return }
        runtimes.removeValue(forKey: id)?.dispose()
        let runtime = LXScriptRuntime(record: items[index].record)
        let token = UUID()
        initTokens[id] = token
        runtimes[id] = runtime
        items[index].state = .initializing
        items[index].declarations = [:]
        items[index].lastPlaybackError = nil
        items[index].lastRefreshFailure = nil

        let task = Task { [weak self] in
            let outcome: Result<[LXPlatform: LXDeclaredSource], Error>
            do {
                outcome = .success(try await runtime.initialize())
            } catch {
                outcome = .failure(error)
            }
            guard let self else {
                runtime.dispose()
                return
            }
            guard self.initTokens[id] == token, self.runtimes[id] === runtime else {
                runtime.dispose()
                return
            }
            self.initTasks.removeValue(forKey: id)
            self.initTokens.removeValue(forKey: id)
            guard let currentIndex = self.items.firstIndex(where: { $0.id == id }) else {
                runtime.dispose()
                self.runtimes.removeValue(forKey: id)
                return
            }
            switch outcome {
            case .success(let declarations):
                self.items[currentIndex].declarations = declarations
                self.items[currentIndex].state = .ready
                self.items[currentIndex].lastInitialization = LXScriptInitializationResult(
                    date: Date(),
                    succeeded: true,
                    message: nil
                )
            case .failure(let error):
                self.runtimes.removeValue(forKey: id)?.dispose()
                self.items[currentIndex].declarations = [:]
                self.items[currentIndex].state = .failed(error.localizedDescription)
                self.items[currentIndex].lastInitialization = LXScriptInitializationResult(
                    date: Date(),
                    succeeded: false,
                    message: error.localizedDescription
                )
            }
        }
        initTasks[id] = task
    }

    private func waitForInitialization(of ids: [UUID]) async {
        let tasks = ids.compactMap { initTasks[$0] }
        for task in tasks {
            await task.value
        }
    }

    private func persist() {
        DiskStore.save(items.map { $0.record }, to: "lx-sources.json")
    }

    // MARK: - Import

    func importScript(from url: URL) async throws -> LXScriptRecord {
        let text = try await downloadScript(from: url)
        return try await importScript(text: text, sourceURL: url.absoluteString)
    }

    /// Downloads and validates a remote script without committing it, so the
    /// UI can preview metadata and platform declarations before confirmation.
    func previewScript(from url: URL) async throws -> LXScriptImportPreview {
        let text = try await downloadScript(from: url)
        let label = url.lastPathComponent.isEmpty
            ? (url.host ?? url.absoluteString)
            : url.lastPathComponent
        return try await previewScript(
            text: text,
            sourceLabel: label,
            sourceURL: url.absoluteString
        )
    }

    private func downloadScript(from url: URL) async throws -> String {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw LXImportError.invalidURL
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("RoyMMusic-LX-Importer", forHTTPHeaderField: "User-Agent")
        let data: Data
        do {
            let (body, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse,
               !(200..<300).contains(http.statusCode) {
                throw LXImportError.downloadFailed("HTTP \(http.statusCode)")
            }
            data = body
        } catch let error as LXImportError {
            throw error
        } catch {
            throw LXImportError.downloadFailed(error.localizedDescription)
        }
        guard data.count <= Self.maxScriptBytes else {
            throw LXImportError.tooLarge
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw LXImportError.invalidText
        }
        return text
    }

    func importScript(text: String, sourceURL: String? = nil) async throws -> LXScriptRecord {
        let validated = try Self.validateScript(text)
        let metadata = validated.metadata

        var record = LXScriptRecord(
            metadata: metadata,
            rawScript: text,
            enabled: true,
            addedAt: Date(),
            sourceURL: sourceURL
        )
        let runtime = LXScriptRuntime(record: record)
        let declarations: [LXPlatform: LXDeclaredSource]
        do {
            declarations = try await runtime.initialize()
        } catch {
            runtime.dispose()
            throw error
        }

        let initialization = LXScriptInitializationResult(
            date: Date(),
            succeeded: true,
            message: nil
        )
        if let existingIndex = items.firstIndex(where: { $0.record.metadata.name == metadata.name }) {
            let existingID = items[existingIndex].id
            refreshTokens.removeValue(forKey: existingID)
            checkTokens.removeValue(forKey: existingID)
            discardRuntime(for: existingID)
            record.id = existingID
            record.enabled = items[existingIndex].record.enabled
            record.addedAt = items[existingIndex].record.addedAt
            runtimes[existingID] = runtime
            items[existingIndex].record = record
            items[existingIndex].state = .ready
            items[existingIndex].declarations = declarations
            items[existingIndex].lastPlaybackError = nil
            items[existingIndex].lastInitialization = initialization
            items[existingIndex].isRefreshing = false
            items[existingIndex].lastRefreshFailure = nil
            items[existingIndex].isCheckingForUpdates = false
            items[existingIndex].updateCheck = nil
            items[existingIndex].updateCheckFailure = nil
        } else {
            runtimes[record.id] = runtime
            items.append(
                LXScriptItem(
                    record: record,
                    state: .ready,
                    declarations: declarations,
                    lastInitialization: initialization
                )
            )
        }
        persist()
        return record
    }

    /// Validates, initializes and describes a script without persisting it.
    /// The caller must explicitly confirm (for example by calling
    /// `importScript(text:sourceURL:)`) before the source is enabled.
    func previewScript(
        text: String,
        sourceLabel: String,
        sourceURL: String? = nil,
        fileName: String? = nil
    ) async throws -> LXScriptImportPreview {
        let validated = try Self.validateScript(text)
        let metadata = validated.metadata
        var warnings: [String] = []

        if !validated.hadVersion {
            warnings.append(String(localized: "脚本未声明 @version，将使用默认版本 1.0.0。"))
        }
        if let fileName {
            let lowercased = fileName.lowercased()
            if !lowercased.hasSuffix(".js") {
                warnings.append(
                    String(localized: "所选文件「\(fileName)」的扩展名不是 .js，请确认它是洛雪 JS 自定义源脚本。")
                )
            }
        }
        if validated.byteCount > (Self.maxScriptBytes * 3) / 4 {
            warnings.append(
                String(localized: "脚本大小接近 2 MB 上限，过大可能影响初始化速度。")
            )
        }
        if items.contains(where: { $0.record.metadata.name == metadata.name }) {
            warnings.append(
                String(
                    localized: "已存在同名脚本「\(metadata.name)」；确认导入会替换原脚本，并保留原有启用状态与导入时间。"
                )
            )
        }

        let record = LXScriptRecord(
            metadata: metadata,
            rawScript: text,
            enabled: true,
            addedAt: Date(),
            sourceURL: sourceURL
        )
        let runtime = LXScriptRuntime(record: record)
        let declarations: [LXPlatform: LXDeclaredSource]
        do {
            declarations = try await runtime.initialize()
        } catch {
            runtime.dispose()
            throw error
        }
        runtime.dispose()

        let platforms = Self.platformSupports(from: declarations)
        if platforms.isEmpty {
        warnings.append(
            String(localized: "脚本没有声明可用的 musicUrl 平台，导入后无法解析播放地址。")
        )
        }

        return LXScriptImportPreview(
            metadata: metadata,
            scriptByteCount: validated.byteCount,
            sourceLabel: sourceLabel,
            sourceURL: sourceURL,
            rawScript: text,
            platforms: platforms,
            warnings: warnings,
            replacesExistingScript: items.contains(where: { $0.record.metadata.name == metadata.name })
        )
    }

    /// Imports the given scripts one after another. Every script goes through
    /// the same validation and initialization as a manual import; failures do
    /// not stop the remaining scripts.
    func importScripts(_ requests: [LXScriptImportRequest]) async -> LXScriptBatchImportSummary {
        var entries: [LXScriptBatchImportSummary.Entry] = []
        for request in requests {
            do {
                let record = try await importScript(
                    text: request.text,
                    sourceURL: request.sourceURL
                )
                entries.append(
                    LXScriptBatchImportSummary.Entry(
                        label: request.label,
                        name: record.metadata.name,
                        version: record.metadata.version,
                        succeeded: true,
                        message: nil
                    )
                )
            } catch {
                entries.append(
                    LXScriptBatchImportSummary.Entry(
                        label: request.label,
                        name: nil,
                        version: nil,
                        succeeded: false,
                        message: error.localizedDescription
                    )
                )
            }
        }
        return LXScriptBatchImportSummary(entries: entries)
    }

    private struct ValidatedScript {
        let metadata: LXScriptMetadata
        let hadVersion: Bool
        let byteCount: Int
    }

    private static func validateScript(_ text: String) throws -> ValidatedScript {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LXImportError.emptyScript
        }
        guard text.utf8.count <= Self.maxScriptBytes else {
            throw LXImportError.tooLarge
        }
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("["),
           let data = trimmed.data(using: .utf8),
           (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) != nil {
            throw LXImportError.looksLikeJSON
        }
        guard let analysis = Self.metadataAnalysis(from: text) else {
            throw LXImportError.missingMetadata
        }
        return ValidatedScript(
            metadata: analysis.metadata,
            hadVersion: analysis.hadVersion,
            byteCount: text.utf8.count
        )
    }

    /// Compares dotted numeric versions (with an optional leading `v`). Unknown
    /// version schemes that differ from the installed string are treated as a
    /// newer candidate so the user can decide using the versions shown in the
    /// UI; identical strings are always `same`.
    private static func versionRelation(
        remote: String,
        local: String
    ) -> LXScriptVersionRelation {
        if remote == local { return .same }
        guard let remoteParts = versionParts(remote),
              let localParts = versionParts(local) else {
            return .newer
        }
        let count = max(remoteParts.count, localParts.count)
        for index in 0..<count {
            let remotePart = index < remoteParts.count ? remoteParts[index] : 0
            let localPart = index < localParts.count ? localParts[index] : 0
            if remotePart < localPart { return .older }
            if remotePart > localPart { return .newer }
        }
        // Numerically equivalent strings such as "1.0" and "1.0.0".
        return .same
    }

    private static func versionParts(_ raw: String) -> [Int]? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("v") || text.hasPrefix("V") {
            text.removeFirst()
        }
        guard !text.isEmpty else { return nil }
        var parts: [Int] = []
        for component in text.split(separator: ".", omittingEmptySubsequences: false) {
            let digits = component.prefix { $0.isNumber }
            guard !digits.isEmpty, let value = Int(digits) else { return nil }
            parts.append(value)
        }
        return parts.isEmpty ? nil : parts
    }

    private static func platformSupports(
        from declarations: [LXPlatform: LXDeclaredSource]
    ) -> [LXScriptPlatformSupport] {
        LXPlatform.allCases.compactMap { platform in
            guard let declaration = declarations[platform], declaration.supportsMusicURL else {
                return nil
            }
            return LXScriptPlatformSupport(
                platform: platform,
                name: declaration.name,
                qualities: declaration.qualities
            )
        }
    }

    private static func metadataAnalysis(
        from script: String
    ) -> (metadata: LXScriptMetadata, hadVersion: Bool)? {
        let metadataSource = script.hasPrefix("\u{FEFF}") ? String(script.dropFirst()) : script
        let lines = metadataSource.components(separatedBy: .newlines)
        var values: [String: String] = [:]
        for line in lines.prefix(200) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            var comment: String
            if trimmed.hasPrefix("//") {
                comment = String(trimmed.dropFirst(2))
            } else if trimmed.hasPrefix("/*") {
                comment = String(trimmed.dropFirst(2))
            } else if trimmed.hasPrefix("*") {
                comment = String(trimmed.dropFirst())
            } else {
                continue
            }
            if let end = comment.range(of: "*/") {
                comment = String(comment[..<end.lowerBound])
            }
            for key in ["name", "description", "version", "author", "homepage"] {
                guard values[key] == nil else { continue }
                if let value = metadataValue(in: comment, key: key) {
                    values[key] = value
                }
            }
        }
        guard let name = values["name"], !name.isEmpty else { return nil }
        let declaredVersion = values["version"].flatMap { $0.isEmpty ? nil : $0 }
        let version = declaredVersion ?? "1.0.0"
        let metadata = LXScriptMetadata(
            name: name,
            description: values["description"] ?? "",
            version: version,
            author: values["author"] ?? "",
            homepage: values["homepage"] ?? ""
        )
        return (metadata, declaredVersion != nil)
    }

    private static func metadataValue(in comment: String, key: String) -> String? {
        let marker = "@\(key)"
        guard let range = comment.range(of: marker) else { return nil }
        var remainder = comment[range.upperBound...]
        if let first = remainder.first, first == ":" {
            remainder = remainder.dropFirst()
        } else if let first = remainder.first, !first.isWhitespace {
            return nil
        }
        let value = remainder.trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    // MARK: - Search and resolution

    func searchAll(query: String, limit: Int) async -> LXSourceSearchOutcome {
        await start()
        let platforms = availablePlatforms
        guard !platforms.isEmpty else {
            return LXSourceSearchOutcome(candidates: [], failures: [])
        }
        let qualityMap = platformQualityMap

        let batches = await withTaskGroup(of: LXPlatformSearchBatch.self, returning: [LXPlatformSearchBatch].self) { group in
            for platform in platforms {
                group.addTask {
                    do {
                        let results = try await LXPlatformSearch.search(
                            platform: platform,
                            query: query,
                            limit: limit
                        )
                        return LXPlatformSearchBatch(platform: platform, items: results, errorMessage: nil)
                    } catch is CancellationError {
                        return LXPlatformSearchBatch(platform: platform, items: [], errorMessage: nil)
                    } catch {
                        return LXPlatformSearchBatch(
                            platform: platform,
                            items: [],
                            errorMessage: error.localizedDescription
                        )
                    }
                }
            }
            var collected: [LXPlatformSearchBatch] = []
            for await batch in group {
                collected.append(batch)
            }
            return collected
        }

        guard !Task.isCancelled else {
            return LXSourceSearchOutcome(candidates: [], failures: [])
        }

        let order = Dictionary(uniqueKeysWithValues: LXPlatform.allCases.enumerated().map { ($1, $0) })
        let sortedBatches = batches.sorted {
            (order[$0.platform] ?? 0) < (order[$1.platform] ?? 0)
        }
        var candidates: [TrackCandidate] = []
        var failures: [SourceFailure] = []
        for batch in sortedBatches {
            if let message = batch.errorMessage {
                failures.append(
                    SourceFailure(
                        sourceID: batch.platform.sourceID,
                        sourceName: batch.platform.title,
                        message: message
                    )
                )
            }
            let qualities = qualityMap[batch.platform] ?? []
            guard !qualities.isEmpty else { continue }
            for item in batch.items {
                candidates.append(
                    TrackCandidate(
                        sourceID: batch.platform.sourceID,
                        remoteID: item.songID,
                        title: item.title,
                        artist: item.artist,
                        album: item.album,
                        duration: item.duration,
                        coverURL: item.coverURL,
                        qualities: qualities,
                        lx: LXTrackPayload(
                            platform: batch.platform,
                            songID: item.songID,
                            musicInfoJSON: item.musicInfoJSON
                        )
                    )
                )
            }
        }
        return LXSourceSearchOutcome(candidates: candidates, failures: failures)
    }

    func resolve(lx: LXTrackPayload, quality: AudioQuality) async throws -> ResolvedPlayback? {
        try await resolve(
            lx: lx,
            quality: quality,
            restrictedTo: nil,
            requireEnabled: true,
            recordPlaybackError: true
        )
    }

    /// Resolves using only the specified imported JS source. Used by health
    /// probes and callers that need to pin a payload to one script.
    func resolve(
        lx: LXTrackPayload,
        quality: AudioQuality,
        sourceID: UUID
    ) async throws -> ResolvedPlayback? {
        try await resolve(
            lx: lx,
            quality: quality,
            restrictedTo: [sourceID],
            requireEnabled: true,
            recordPlaybackError: true
        )
    }

    private func resolve(
        lx: LXTrackPayload,
        quality: AudioQuality,
        restrictedTo: Set<UUID>?,
        requireEnabled: Bool,
        recordPlaybackError: Bool
    ) async throws -> ResolvedPlayback? {
        var lastError: Error?
        let snapshot = items
        for item in snapshot where item.state == .ready {
            if requireEnabled && !item.record.enabled { continue }
            if let restrictedTo, !restrictedTo.contains(item.id) { continue }
            guard let declaration = item.declarations[lx.platform],
                  declaration.supportsMusicURL,
                  declaration.qualities.contains(quality),
                  let runtime = runtimes[item.id] else {
                continue
            }
            do {
                let resolution = try await runtime.resolveMusicURL(
                    platform: lx.platform,
                    musicInfoJSON: lx.musicInfoJSON,
                    quality: quality
                )
                let validation = await PlaybackStreamValidator.shared.validate(
                    url: resolution.url,
                    headers: resolution.headers
                )
                try Task.checkCancellation()
                guard validation.isPlayable else {
                    throw validation.error
                }
                if recordPlaybackError {
                    clearPlaybackError(for: item.id)
                }
                return ResolvedPlayback(
                    url: resolution.url,
                    quality: quality,
                    sourceName: lx.platform.title,
                    headers: resolution.headers
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                if recordPlaybackError {
                    setPlaybackError(error, for: item.id)
                }
                continue
            }
        }
        if let lastError {
            throw lastError
        }
        return nil
    }

    // MARK: - Source health probe

    /// Probes one imported script without trusting initialization alone. It
    /// searches one declared platform at a time and resolves/validates through
    /// this script's runtime until a platform works. A multi-platform script is
    /// only failed when every tested platform fails, and transient network
    /// errors are reported separately so they never cause an auto-disable.
    func probe(
        sourceID: UUID,
        query: String,
        timeout: TimeInterval = 50
    ) async -> SourceProbeOutcome {
        guard let startIndex = items.firstIndex(where: { $0.id == sourceID }) else {
            return .unhealthy(String(localized: "未找到该 JS 音源"))
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .unhealthy(String(localized: "检测关键词为空"))
        }
        let deadline = Date().addingTimeInterval(max(1, timeout))

        // Explicit per-source checks may run while the source is disabled, so
        // initialize it here when normal app startup has not done so yet. A
        // previously failed script is not retried; its failure is reported.
        if items[startIndex].state == .idle {
            beginInitialization(for: sourceID)
        }
        if let task = initTasks[sourceID] {
            await task.value
        }
        if Task.isCancelled { return .cancelled }
        guard let index = items.firstIndex(where: { $0.id == sourceID }) else {
            return .unhealthy(String(localized: "未找到该 JS 音源"))
        }
        let item = items[index]
        switch item.state {
        case .failed(let message):
            return .unhealthy(String(localized: "初始化失败：\(message)"))
        case .initializing:
            return .transientFailure(String(localized: "音源尚未完成初始化"))
        case .idle:
            return .transientFailure(String(localized: "音源尚未完成初始化"))
        case .ready:
            break
        }
        guard runtimes[sourceID] != nil else {
            return .transientFailure(String(localized: "音源尚未完成初始化"))
        }

        let platforms = item.supportedPlatforms
        guard !platforms.isEmpty else {
            return .unhealthy(String(localized: "该 JS 音源未声明可用的播放平台或音质"))
        }

        var sawTransient = false
        var lastMessage: String?
        var untested = false

        for platform in platforms {
            if Task.isCancelled { return .cancelled }
            guard let declaration = item.declarations[platform],
                  declaration.supportsMusicURL,
                  !declaration.qualities.isEmpty else {
                continue
            }
            if Date() >= deadline {
                untested = true
                break
            }

            let searchResults: [LXPlatformSearchItem]
            do {
                searchResults = try await LXPlatformSearch.search(
                    platform: platform,
                    query: trimmed,
                    limit: 2
                )
            } catch is CancellationError {
                return .cancelled
            } catch {
                if Task.isCancelled { return .cancelled }
                let outcome = SourceProbeHeuristics.outcome(for: error)
                if outcome.status == .cancelled { return .cancelled }
                if outcome.status == .transientFailure { sawTransient = true }
                let detail = outcome.message ?? error.localizedDescription
                lastMessage = String(localized: "「\(platform.shortTitle)」检测失败：\(detail)")
                continue
            }
            if Task.isCancelled { return .cancelled }
            guard !searchResults.isEmpty else {
                lastMessage = String(localized: "「\(platform.shortTitle)」搜索无结果")
                continue
            }

            candidateLoop: for searchItem in searchResults.prefix(2) {
                let payload = LXTrackPayload(
                    platform: platform,
                    songID: searchItem.songID,
                    musicInfoJSON: searchItem.musicInfoJSON
                )
                for quality in declaration.qualities.sorted(by: <) {
                    if Task.isCancelled { return .cancelled }
                    if Date() >= deadline {
                        untested = true
                        break candidateLoop
                    }
                    do {
                        let playback = try await resolve(
                            lx: payload,
                            quality: quality,
                            restrictedTo: [sourceID],
                            requireEnabled: false,
                            recordPlaybackError: false
                        )
                        if Task.isCancelled { return .cancelled }
                        if playback != nil {
                            return .healthy(
                                String(localized: "通过「\(platform.title)」验证")
                            )
                        }
                        lastMessage = String(localized: "「\(platform.shortTitle)」无法解析")
                    } catch is CancellationError {
                        return .cancelled
                    } catch {
                        if Task.isCancelled { return .cancelled }
                        let outcome = SourceProbeHeuristics.outcome(for: error)
                        if outcome.status == .cancelled { return .cancelled }
                        if outcome.status == .transientFailure { sawTransient = true }
                        let detail = outcome.message ?? error.localizedDescription
                        lastMessage = String(localized: "「\(platform.shortTitle)」检测失败：\(detail)")
                    }
                }
            }
            if untested { break }
        }

        if Task.isCancelled { return .cancelled }
        if untested {
            let timeoutMessage = String(localized: "检测超时，仍有平台未验证")
            if let lastMessage {
                return .transientFailure("\(lastMessage)；\(timeoutMessage)")
            }
            return .transientFailure(timeoutMessage)
        }
        if sawTransient {
            return .transientFailure(lastMessage)
        }
        return .unhealthy(
            lastMessage ?? String(localized: "所有已声明平台均无法解析")
        )
    }

    private func setPlaybackError(_ error: Error, for id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].lastPlaybackError = error.localizedDescription
    }

    private func clearPlaybackError(for id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }),
              items[index].lastPlaybackError != nil else { return }
        items[index].lastPlaybackError = nil
    }
}

private struct LXPlatformSearchBatch: Sendable {
    let platform: LXPlatform
    let items: [LXPlatformSearchItem]
    let errorMessage: String?
}
