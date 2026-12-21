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

    var id: UUID { record.id }
}

struct LXSourceSearchOutcome: Sendable {
    let candidates: [TrackCandidate]
    let failures: [SourceFailure]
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
            return "请输入有效的 http 或 https 链接"
        case .downloadFailed(let message):
            return "下载脚本失败：\(message)"
        case .tooLarge:
            return "脚本文件过大（最多 2 MB）"
        case .invalidText:
            return "脚本不是有效的 UTF-8 文本"
        case .emptyScript:
            return "脚本内容为空"
        case .looksLikeJSON:
            return "这看起来是 JSON 音源。JSON 音源请使用「添加 JSON 音源」导入。"
        case .missingMetadata:
            return "未找到洛雪自定义源元数据（@name 等）"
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

    private static let maxScriptBytes = 2_000_000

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
        guard initTasks[id] == nil else { return }
        discardRuntime(for: id)
        items[index].state = .idle
        items[index].declarations = [:]
        items[index].lastPlaybackError = nil
        if items[index].record.enabled {
            beginInitialization(for: id)
        }
    }

    func delete(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        discardRuntime(for: id)
        items.remove(at: index)
        persist()
    }

    func move(_ id: UUID, by offset: Int) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let destination = index + offset
        guard items.indices.contains(destination) else { return }
        items.swapAt(index, destination)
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
              initTasks[id] == nil else { return }
        runtimes.removeValue(forKey: id)?.dispose()
        let runtime = LXScriptRuntime(record: items[index].record)
        let token = UUID()
        initTokens[id] = token
        runtimes[id] = runtime
        items[index].state = .initializing
        items[index].declarations = [:]
        items[index].lastPlaybackError = nil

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
            case .failure(let error):
                self.runtimes.removeValue(forKey: id)?.dispose()
                self.items[currentIndex].declarations = [:]
                self.items[currentIndex].state = .failed(error.localizedDescription)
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
        return try await importScript(text: text, sourceURL: url.absoluteString)
    }

    func importScript(text: String, sourceURL: String? = nil) async throws -> LXScriptRecord {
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
        guard let metadata = Self.parseMetadata(from: text) else {
            throw LXImportError.missingMetadata
        }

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

        if let existingIndex = items.firstIndex(where: { $0.record.metadata.name == metadata.name }) {
            let existingID = items[existingIndex].id
            discardRuntime(for: existingID)
            record.id = existingID
            record.enabled = items[existingIndex].record.enabled
            record.addedAt = items[existingIndex].record.addedAt
            runtimes[existingID] = runtime
            items[existingIndex].record = record
            items[existingIndex].state = .ready
            items[existingIndex].declarations = declarations
            items[existingIndex].lastPlaybackError = nil
        } else {
            runtimes[record.id] = runtime
            items.append(
                LXScriptItem(
                    record: record,
                    state: .ready,
                    declarations: declarations
                )
            )
        }
        persist()
        return record
    }

    private static func parseMetadata(from script: String) -> LXScriptMetadata? {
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
        let version = values["version"].flatMap { $0.isEmpty ? nil : $0 } ?? "1.0.0"
        return LXScriptMetadata(
            name: name,
            description: values["description"] ?? "",
            version: version,
            author: values["author"] ?? "",
            homepage: values["homepage"] ?? ""
        )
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
        var lastError: Error?
        let snapshot = items
        for item in snapshot where item.record.enabled && item.state == .ready {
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
                clearPlaybackError(for: item.id)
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
                setPlaybackError(error, for: item.id)
                continue
            }
        }
        if let lastError {
            throw lastError
        }
        return nil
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
