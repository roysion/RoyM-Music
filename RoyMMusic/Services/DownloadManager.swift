import Foundation
import Combine

enum DownloadError: LocalizedError {
    case notDownloadable
    case alreadyDownloaded
    case alreadyDownloading
    case badResponse

    var errorDescription: String? {
        switch self {
        case .notDownloadable:
            return "只有线上音源的歌曲可以下载，内置与本地曲目已经离线可用。"
        case .alreadyDownloaded:
            return "这首歌已经下载过了。"
        case .alreadyDownloading:
            return "这首歌正在下载中。"
        case .badResponse:
            return "服务器没有返回有效的音频文件。"
        }
    }
}

/// Outcome of a batch download request. Tracks that were already downloaded or
/// already downloading when their turn came are counted separately and skipped,
/// so the batch never starts duplicate downloads.
struct BatchDownloadResult: Sendable {
    var completed: [Track] = []
    var failed: [String] = []
    var skippedDownloaded: Int = 0
    var skippedDownloading: Int = 0
    var unsupported: Int = 0
    var isCancelled: Bool = false
}

enum DownloadTransferState: String, Codable, Sendable {
    case downloading
    case paused
    case failed
}

/// A in-progress/paused/failed download shown in the download manager. Completed
/// downloads stay in `items`; a transfer is removed once its item is saved.
struct DownloadTransfer: Identifiable, Sendable {
    var track: Track
    var state: DownloadTransferState
    var progress: Double?
    var bytesWritten: Int64 = 0
    var expectedBytes: Int64?
    var quality: AudioQuality?
    var message: String?
    var hasResumeData: Bool = false
    var updatedAt: Date = Date()

    var id: String { track.identityKey }
}

@MainActor
final class DownloadManager: ObservableObject {
    @Published private(set) var items: [DownloadedTrack] = []
    @Published private(set) var activeIDs: Set<String> = []
    /// Running, paused and failed downloads. Paused/failed entries survive
    /// relaunches together with their URLSession resume data when available.
    @Published private(set) var transfers: [DownloadTransfer] = []

    private let registry: SourceRegistry
    private let settings: SettingsStore
    private let delegate: DownloadTransferDelegate
    private let session: URLSession
    private let resumeDirectory: URL

    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var taskKeys: [Int: String] = [:]
    private var usedResumeData: Set<String> = []
    private var pausingIDs: Set<String> = []
    private var finalizingIDs: Set<String> = []
    private var waiters: [String: [Waiter]] = [:]
    private var lastProgressPersist: [String: Date] = [:]

    private static let resumeRecordsFile = "download-resume.json"

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
    }

    /// Everything needed to offer a paused download again after a relaunch.
    /// The binary resume blob itself lives in `DownloadResume/<hash>.resume`.
    private struct ResumeRecord: Codable {
        var track: Track
        var state: DownloadTransferState
        var progress: Double?
        var bytesWritten: Int64 = 0
        var expectedBytes: Int64?
        var quality: AudioQuality?
        var message: String?
        var updatedAt: Date = Date()
    }

    init(registry: SourceRegistry, settings: SettingsStore) {
        self.registry = registry
        self.settings = settings

        let resumeDirectory = DiskStore.appSupportDirectory
            .appendingPathComponent("DownloadResume", isDirectory: true)
        try? FileManager.default.createDirectory(at: resumeDirectory, withIntermediateDirectories: true)
        self.resumeDirectory = resumeDirectory

        let transferDelegate = DownloadTransferDelegate()
        self.delegate = transferDelegate

        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 60 * 60
        configuration.waitsForConnectivity = true
        let queue = OperationQueue()
        queue.name = "RoyMMusic.downloads"
        queue.maxConcurrentOperationCount = 1
        self.session = URLSession(configuration: configuration, delegate: transferDelegate, delegateQueue: queue)

        if let saved = DiskStore.load([DownloadedTrack].self, from: "downloads.json") {
            items = saved
        }
        loadResumeRecords()

        transferDelegate.onProgress = { [weak self] taskIdentifier, _, totalWritten, expected in
            Task { @MainActor [weak self] in
                self?.handleProgress(
                    taskIdentifier: taskIdentifier,
                    totalWritten: totalWritten,
                    expected: expected
                )
            }
        }
        transferDelegate.onComplete = { [weak self] taskIdentifier, stagedURL, response in
            Task { @MainActor [weak self] in
                await self?.handleDownloadFinished(
                    taskIdentifier: taskIdentifier,
                    stagedURL: stagedURL,
                    response: response
                )
            }
        }
        transferDelegate.onFailure = { [weak self] taskIdentifier, error, resumeData in
            Task { @MainActor [weak self] in
                self?.handleTaskFailure(
                    taskIdentifier: taskIdentifier,
                    error: error,
                    resumeData: resumeData
                )
            }
        }

        persistTransfers()
    }

    var totalBytes: Int64 {
        items.reduce(0) { $0 + $1.fileSize }
    }

    func downloadedItem(for track: Track) -> DownloadedTrack? {
        items.first { $0.id == track.identityKey }
    }

    func isDownloaded(_ track: Track) -> Bool {
        downloadedItem(for: track) != nil
    }

    func isDownloading(_ track: Track) -> Bool {
        activeIDs.contains(track.identityKey)
    }

    func fileURL(for item: DownloadedTrack) -> URL {
        DiskStore.downloadsDirectory.appendingPathComponent(item.fileName)
    }

    // MARK: - Public download entry points

    /// Downloads a remote track and resolves once the item is saved. Pressing
    /// download for a paused/failed track resumes it using URLSession resume data
    /// when available; if resume data is missing or rejected the track is fetched
    /// again from a freshly resolved source URL.
    func download(_ track: Track) async throws {
        guard track.kind == .remote else { throw DownloadError.notDownloadable }
        guard !isDownloaded(track) else { throw DownloadError.alreadyDownloaded }
        let key = track.identityKey
        guard !activeIDs.contains(key) else { throw DownloadError.alreadyDownloading }

        try await beginDownload(track, allowResumeData: true)

        if isDownloaded(track) { return }
        guard transfers.contains(where: { $0.id == key }) else { throw CancellationError() }
        try await waitForCompletion(key)
    }

    /// Downloads the requested remote tracks sequentially using the regular
    /// `download(_:)` path. Already downloaded/downloading items are skipped.
    /// Pausing a transfer leaves the batch waiting on that item, matching the
    /// behaviour of the single-download API.
    func downloadBatch(_ tracks: [Track]) async -> BatchDownloadResult {
        var result = BatchDownloadResult()
        var seen = Set<String>()

        for track in tracks {
            if Task.isCancelled {
                result.isCancelled = true
                break
            }
            guard seen.insert(track.identityKey).inserted else { continue }
            guard track.kind == .remote else {
                result.unsupported += 1
                continue
            }
            if isDownloaded(track) {
                result.skippedDownloaded += 1
                continue
            }
            if isDownloading(track) {
                result.skippedDownloading += 1
                continue
            }

            do {
                try await download(track)
                result.completed.append(track)
            } catch let error as DownloadError {
                switch error {
                case .alreadyDownloaded:
                    result.skippedDownloaded += 1
                case .alreadyDownloading:
                    result.skippedDownloading += 1
                case .notDownloadable:
                    result.unsupported += 1
                case .badResponse:
                    result.failed.append("《\(track.title)》：\(error.localizedDescription)")
                }
            } catch is CancellationError {
                result.isCancelled = true
                break
            } catch {
                result.failed.append("《\(track.title)》：\(error.localizedDescription)")
            }
        }
        return result
    }

    /// Pause the transfer, saving URLSession resume data when the system provides
    /// it. The task is cancelled, so the current `download(_:)` call stays pending
    /// until the user resumes (or the caller task is cancelled).
    func pauseDownload(_ track: Track) {
        let key = track.identityKey
        guard let index = transfers.firstIndex(where: { $0.id == key }),
              transfers[index].state == .downloading,
              !finalizingIDs.contains(key) else {
            return
        }
        guard pausingIDs.insert(key).inserted else { return }

        guard let task = tasks[key] else {
            // The source URL is still being resolved. Mark it paused so the
            // resolve result is discarded when it arrives.
            pausingIDs.remove(key)
            activeIDs.remove(key)
            transfers[index].state = .paused
            transfers[index].progress = nil
            transfers[index].hasResumeData = resumeDataExists(for: key)
            transfers[index].message = transfers[index].hasResumeData
                ? nil
                : "没有可用的续传数据，继续时会重新下载。"
            transfers[index].updatedAt = Date()
            persistTransfers()
            return
        }

        task.cancel(byProducingResumeData: { [weak self] resumeData in
            Task { @MainActor in
                self?.completePause(key: key, resumeData: resumeData)
            }
        })
    }

    /// Resume a paused or retry a failed transfer. Safe to call repeatedly.
    func resumeDownload(_ track: Track) {
        guard track.kind == .remote, !isDownloaded(track) else { return }
        let key = track.identityKey
        guard !activeIDs.contains(key) else { return }
        guard let index = transfers.firstIndex(where: { $0.id == key }),
              transfers[index].state == .paused || transfers[index].state == .failed else {
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.beginDownload(track, allowResumeData: true)
            } catch {
                // beginDownload records permanent failures on the transfer. A
                // cancellation here just leaves the transfer paused/removed.
            }
        }
    }

    func retryDownload(_ track: Track) {
        resumeDownload(track)
    }

    /// Remove a transfer and its resume data without creating a library item.
    func cancelDownload(_ track: Track) {
        let key = track.identityKey
        guard transfers.contains(where: { $0.id == key }) else { return }
        removeTask(for: key)
        activeIDs.remove(key)
        pausingIDs.remove(key)
        usedResumeData.remove(key)
        finalizingIDs.remove(key)
        removeTransfer(key)
        removeResumeData(for: key)
        resolveWaiters(key, throwing: CancellationError())
        persistTransfers()
    }

    func hasResumeData(for track: Track) -> Bool {
        resumeDataExists(for: track.identityKey)
    }

    // MARK: - Metadata editing

    /// Updates title/artist/album for a completed download. The file on disk and
    /// its quality/cover metadata are preserved. Changing title/artist changes the
    /// song's identity, so a collision with another download (or a pending
    /// transfer) is rejected.
    @discardableResult
    func updateMetadata(
        _ item: DownloadedTrack,
        title: String,
        artist: String,
        album: String
    ) throws -> DownloadedTrack {
        let trimmedTitle = title.lxTrimmed
        guard !trimmedTitle.isEmpty else { throw TrackMetadataError.emptyTitle }
        let trimmedArtist = artist.lxTrimmed.isEmpty ? "未知歌手" : artist.lxTrimmed
        let trimmedAlbum = album.lxTrimmed
        let oldKey = item.track.identityKey
        let newKey = Track.identityKey(title: trimmedTitle, artist: trimmedArtist)

        if newKey != oldKey, hasIdentityConflict(newKey, excludingOldKey: oldKey) {
            throw TrackMetadataError.duplicateIdentity(trimmedTitle)
        }
        guard let index = items.firstIndex(where: { $0.id == oldKey }) else {
            throw TrackMetadataError.notFound
        }

        var updated = items[index]
        updated.track.title = trimmedTitle
        updated.track.artist = trimmedArtist
        updated.track.album = trimmedAlbum
        items[index] = updated
        persist()
        return updated
    }

    /// True when another downloaded item or pending transfer already uses this
    /// title+artist identity. `excludingOldKey` allows editing without changing
    /// the identity (for example album-only edits).
    func hasIdentityConflict(_ identityKey: String, excludingOldKey: String? = nil) -> Bool {
        if let excludingOldKey, identityKey == excludingOldKey { return false }
        if items.contains(where: { $0.id == identityKey }) { return true }
        return transfers.contains(where: { $0.id == identityKey })
    }

    // MARK: - Storage

    /// Counts files in the downloads directory and resume directory that are not
    /// referenced by a completed download, a pending transfer or the caller's
    /// library references. The preview never deletes anything.
    func cleanupPreview(referencedFileNames: Set<String>) -> StorageCleanupSummary {
        var keep = referencedFileNames
        for item in items {
            keep.insert(item.fileName)
            if let cover = item.track.localCoverFile, !cover.isEmpty {
                keep.insert(cover)
            }
        }
        var summary = StorageMaintenance.cleanupPreview(
            in: DiskStore.downloadsDirectory,
            keeping: keep
        )
        let staleResumeFiles = staleResumeFiles()
        summary.resumeFileCount = staleResumeFiles.count
        summary.resumeBytes = StorageMaintenance.totalBytes(for: staleResumeFiles)
        return summary
    }

    /// Removes unreferenced audio/cover files and orphaned resume data. Active
    /// transfers and any file referenced by favourites, playlists or history are
    /// preserved.
    @discardableResult
    func cleanupStaleFiles(referencedFileNames: Set<String>) -> StorageCleanupSummary {
        var keep = referencedFileNames
        for item in items {
            keep.insert(item.fileName)
            if let cover = item.track.localCoverFile, !cover.isEmpty {
                keep.insert(cover)
            }
        }
        var summary = StorageMaintenance.cleanupStaleFiles(
            in: DiskStore.downloadsDirectory,
            keeping: keep
        )

        let staleResumeFiles = staleResumeFiles()
        for url in staleResumeFiles {
            let size = StorageMaintenance.fileSize(at: url)
            DiskStore.removeFile(at: url)
            summary.resumeFileCount += 1
            summary.resumeBytes += size
        }
        return summary
    }

    func delete(_ item: DownloadedTrack) {
        DiskStore.removeFile(at: fileURL(for: item))
        if let cover = item.track.localCoverFile {
            DiskStore.removeFile(at: DownloadedCoverCache.url(for: cover))
        }
        items.removeAll { $0.id == item.id }
        persist()
    }

    func clearAll() {
        for item in items {
            DiskStore.removeFile(at: fileURL(for: item))
            if let cover = item.track.localCoverFile {
                DiskStore.removeFile(at: DownloadedCoverCache.url(for: cover))
            }
        }
        items = []
        persist()
    }

    /// Stops transfers, discards resume data and removes every completed download.
    func clearAllDownloads() {
        cancelAllTransfers()
        clearAll()
    }

    // MARK: - Existing maintenance

    /// Older downloads stored only a remote cover URL. Backfill local cover
    /// files while the device is online so offline playback can show artwork.
    func backfillCoversIfNeeded() async {
        for index in items.indices {
            guard items[index].track.localCoverFile == nil,
                  let coverURL = items[index].track.coverURL,
                  !coverURL.isEmpty else {
                continue
            }
            guard let local = await DownloadedCoverCache.cache(coverURL: coverURL) else {
                continue
            }
            items[index].track.localCoverFile = local
            persist()
        }
    }

    func reset() {
        cancelAllTransfers()
        clearAll()
        DiskStore.remove("downloads.json")
        DiskStore.remove(Self.resumeRecordsFile)
        for file in StorageMaintenance.regularFiles(in: resumeDirectory) {
            DiskStore.removeFile(at: file)
        }
    }

    // MARK: - Download lifecycle

    private func beginDownload(_ track: Track, allowResumeData: Bool) async throws {
        let key = track.identityKey
        guard track.kind == .remote else { throw DownloadError.notDownloadable }
        guard !isDownloaded(track) else { throw DownloadError.alreadyDownloaded }
        guard !activeIDs.contains(key) else { return }

        activeIDs.insert(key)
        if let index = transfers.firstIndex(where: { $0.id == key }) {
            transfers[index].state = .downloading
            transfers[index].progress = nil
            transfers[index].message = nil
            transfers[index].hasResumeData = resumeDataExists(for: key)
            transfers[index].updatedAt = Date()
        } else {
            transfers.insert(DownloadTransfer(track: track, state: .downloading, progress: nil), at: 0)
        }
        persistTransfers()

        if allowResumeData, let data = loadResumeData(for: key) {
            usedResumeData.insert(key)
            let task = session.downloadTask(withResumeData: data)
            install(task, for: key)
            return
        }

        do {
            try await startFreshTask(for: track)
        } catch {
            activeIDs.remove(key)
            if error is CancellationError || Task.isCancelled {
                removeTransfer(key)
                persistTransfers()
                throw CancellationError()
            }
            markFailed(key: key, error: error, resumeData: nil)
            throw error
        }
    }

    /// Resolves a fresh source URL and installs a URLSession download task. The
    /// caller must have already marked the transfer as downloading and active.
    private func startFreshTask(for track: Track) async throws {
        let key = track.identityKey
        guard activeIDs.contains(key),
              let index = transfers.firstIndex(where: { $0.id == key }),
              transfers[index].state == .downloading else {
            return
        }
        guard tasks[key] == nil else { return }

        let resolved = try await registry.resolveRemote(
            track: track,
            preferredQuality: settings.settings.preferredQuality
        )
        if Task.isCancelled { throw CancellationError() }

        // The user may have paused, cancelled or finished this track while the
        // source URL was being resolved.
        guard activeIDs.contains(key),
              let currentIndex = transfers.firstIndex(where: { $0.id == key }),
              transfers[currentIndex].state == .downloading,
              tasks[key] == nil else {
            return
        }

        var request = URLRequest(url: resolved.url)
        request.timeoutInterval = 120
        for (key, value) in resolved.headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        transfers[currentIndex].quality = resolved.quality
        usedResumeData.remove(key)
        let task = session.downloadTask(with: request)
        install(task, for: key)
    }

    private func install(_ task: URLSessionDownloadTask, for key: String) {
        tasks[key] = task
        taskKeys[task.taskIdentifier] = key
        task.resume()
        persistTransfers()
    }

    private func removeTask(for key: String) {
        guard let task = tasks.removeValue(forKey: key) else { return }
        taskKeys.removeValue(forKey: task.taskIdentifier)
    }

    private func persist() {
        DiskStore.save(items, to: "downloads.json")
    }

    private func persistTransfers() {
        let records = transfers.map { transfer in
            ResumeRecord(
                track: transfer.track,
                state: transfer.state,
                progress: transfer.progress,
                bytesWritten: transfer.bytesWritten,
                expectedBytes: transfer.expectedBytes,
                quality: transfer.quality,
                message: transfer.message,
                updatedAt: transfer.updatedAt
            )
        }
        if records.isEmpty {
            DiskStore.remove(Self.resumeRecordsFile)
        } else {
            DiskStore.save(records, to: Self.resumeRecordsFile)
        }
    }

    private func loadResumeRecords() {
        guard let records = DiskStore.load([ResumeRecord].self, from: Self.resumeRecordsFile) else {
            return
        }
        var restored: [DownloadTransfer] = []
        var seen = Set<String>()
        for record in records {
            let key = record.track.identityKey
            guard seen.insert(key).inserted else { continue }
            if isDownloaded(record.track) {
                removeResumeData(for: key)
                continue
            }
            let hasData = resumeDataExists(for: key)
            var state = record.state
            var message = record.message
            if state == .downloading {
                if hasData {
                    state = .paused
                } else {
                    state = .failed
                    message = "上次下载被中断，点击重试会重新下载。"
                }
            } else if state == .paused, !hasData, message == nil {
                message = "没有可用的续传数据，继续时会重新下载。"
            }
            restored.append(
                DownloadTransfer(
                    track: record.track,
                    state: state,
                    progress: record.progress,
                    bytesWritten: record.bytesWritten,
                    expectedBytes: record.expectedBytes,
                    quality: record.quality,
                    message: message,
                    hasResumeData: hasData,
                    updatedAt: record.updatedAt
                )
            )
        }
        transfers = restored.sorted { $0.updatedAt > $1.updatedAt }
    }

    // MARK: - URLSession callbacks

    private func handleProgress(taskIdentifier: Int, totalWritten: Int64, expected: Int64) {
        guard let key = taskKeys[taskIdentifier],
              let index = transfers.firstIndex(where: { $0.id == key }),
              transfers[index].state == .downloading else {
            return
        }
        transfers[index].bytesWritten = totalWritten
        if expected > 0 {
            transfers[index].expectedBytes = expected
            transfers[index].progress = min(1, max(0, Double(totalWritten) / Double(expected)))
        }
        let now = Date()
        if now.timeIntervalSince(lastProgressPersist[key] ?? .distantPast) > 1.5 {
            lastProgressPersist[key] = now
            persistTransfers()
        }
    }

    private func handleDownloadFinished(
        taskIdentifier: Int,
        stagedURL: URL,
        response: URLResponse?
    ) async {
        guard let key = taskKeys[taskIdentifier] else {
            DiskStore.removeFile(at: stagedURL)
            return
        }
        guard let index = transfers.firstIndex(where: { $0.id == key }) else {
            removeTask(for: key)
            DiskStore.removeFile(at: stagedURL)
            return
        }
        let track = transfers[index].track
        let quality = transfers[index].quality
        removeTask(for: key)
        pausingIDs.remove(key)
        finalizingIDs.insert(key)

        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            DiskStore.removeFile(at: stagedURL)
            finalizingIDs.remove(key)
            if usedResumeData.contains(key) {
                retryWithoutResumeData(key: key)
            } else {
                markFailed(key: key, error: DownloadError.badResponse, resumeData: nil)
            }
            return
        }

        let fileExtension = DownloadManager.fileExtension(for: http, url: http.url)
        let fileName = "\(UUID().uuidString).\(fileExtension)"
        let destination = DiskStore.downloadsDirectory.appendingPathComponent(fileName)
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: stagedURL, to: destination)
        } catch {
            DiskStore.removeFile(at: stagedURL)
            finalizingIDs.remove(key)
            if usedResumeData.contains(key) {
                retryWithoutResumeData(key: key)
            } else {
                markFailed(
                    key: key,
                    error: NSError(
                        domain: "RoyMMusic.Download",
                        code: 2,
                        userInfo: [NSLocalizedDescriptionKey: "无法保存下载的音频文件。"]
                    ),
                    resumeData: nil
                )
            }
            return
        }

        removeResumeData(for: key)
        let localCoverFile = await DownloadedCoverCache.cache(
            coverURL: track.coverImageURL?.absoluteString ?? track.coverURL
        )

        // The transfer may have been cancelled or cleared while the cover was
        // being fetched. Do not resurrect a removed item.
        guard transfers.contains(where: { $0.id == key }) else {
            DiskStore.removeFile(at: destination)
            finalizingIDs.remove(key)
            usedResumeData.remove(key)
            activeIDs.remove(key)
            resolveWaiters(key, throwing: CancellationError())
            return
        }

        let attributes = try? FileManager.default.attributesOfItem(atPath: destination.path)
        let fileSize = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        let offlineTrack = Track(
            id: "downloaded::\(UUID().uuidString)",
            title: track.title,
            artist: track.artist,
            album: track.album,
            duration: track.duration,
            coverURL: track.coverImageURL?.absoluteString ?? track.coverURL,
            coverAssetName: track.coverAssetName,
            localCoverFile: localCoverFile,
            kind: .downloaded,
            sourceID: nil,
            remoteID: nil,
            resource: fileName,
            qualities: quality.map { [$0] } ?? [],
            alternates: []
        )
        let item = DownloadedTrack(
            track: offlineTrack,
            fileName: fileName,
            quality: quality,
            downloadedAt: Date(),
            fileSize: fileSize
        )

        finalizingIDs.remove(key)
        activeIDs.remove(key)
        usedResumeData.remove(key)
        items.insert(item, at: 0)
        removeTransfer(key)
        persist()
        persistTransfers()
        resolveWaiters(key, throwing: nil)
    }

    private func handleTaskFailure(taskIdentifier: Int, error: Error, resumeData: Data?) {
        guard let key = taskKeys[taskIdentifier] else { return }
        guard transferExists(key) else {
            removeTask(for: key)
            activeIDs.remove(key)
            pausingIDs.remove(key)
            return
        }

        if pausingIDs.contains(key) {
            completePause(key: key, resumeData: resumeData ?? DownloadManager.resumeData(from: error))
            return
        }

        removeTask(for: key)

        if usedResumeData.contains(key) {
            // Resume data can be rejected when a signed source URL expired. Drop
            // it and try exactly one fresh resolution instead of failing forever.
            retryWithoutResumeData(key: key)
            return
        }

        activeIDs.remove(key)
        markFailed(key: key, error: error, resumeData: resumeData)
    }

    private func completePause(key: String, resumeData: Data?) {
        if finalizingIDs.contains(key) {
            pausingIDs.remove(key)
            return
        }
        guard let index = transfers.firstIndex(where: { $0.id == key }) else {
            pausingIDs.remove(key)
            return
        }
        let wasPausing = pausingIDs.remove(key) != nil
        let hasActiveTask = activeIDs.contains(key) && tasks[key] != nil

        if let resumeData, wasPausing || !hasActiveTask {
            saveResumeData(resumeData, for: key)
        }

        if wasPausing {
            removeTask(for: key)
            activeIDs.remove(key)
            transfers[index].state = .paused
            transfers[index].progress = nil
            transfers[index].hasResumeData = resumeDataExists(for: key)
            transfers[index].message = transfers[index].hasResumeData
                ? nil
                : "暂停时未能保存续传数据，继续时会重新下载。"
            transfers[index].updatedAt = Date()
            persistTransfers()
        } else if resumeData != nil, transfers[index].state != .downloading {
            transfers[index].hasResumeData = resumeDataExists(for: key)
            transfers[index].message = nil
            persistTransfers()
        }
    }

    /// Discards resume data and starts again with a fresh source resolution. The
    /// transfer stays in the active set so the user-visible state remains smooth.
    private func retryWithoutResumeData(key: String) {
        guard let index = transfers.firstIndex(where: { $0.id == key }) else {
            activeIDs.remove(key)
            return
        }
        let track = transfers[index].track
        usedResumeData.remove(key)
        removeResumeData(for: key)
        transfers[index].state = .downloading
        transfers[index].progress = nil
        transfers[index].bytesWritten = 0
        transfers[index].expectedBytes = nil
        transfers[index].quality = nil
        transfers[index].message = nil
        transfers[index].hasResumeData = false
        transfers[index].updatedAt = Date()
        persistTransfers()

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.startFreshTask(for: track)
            } catch {
                self.activeIDs.remove(key)
                if error is CancellationError || Task.isCancelled {
                    self.removeTransfer(key)
                    self.persistTransfers()
                } else {
                    self.markFailed(key: key, error: error, resumeData: nil)
                }
            }
        }
    }

    private func markFailed(key: String, error: Error, resumeData: Data?) {
        removeTask(for: key)
        activeIDs.remove(key)
        finalizingIDs.remove(key)
        if let resumeData {
            saveResumeData(resumeData, for: key)
        }
        if let index = transfers.firstIndex(where: { $0.id == key }) {
            transfers[index].state = .failed
            transfers[index].progress = nil
            transfers[index].message = error.localizedDescription
            transfers[index].hasResumeData = resumeDataExists(for: key)
            transfers[index].updatedAt = Date()
            persistTransfers()
        }
        resolveWaiters(key, throwing: error)
    }

    // MARK: - Waiters (async download callers)

    private func waitForCompletion(_ key: String) async throws {
        let waiterID = UUID()
        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                waiters[key, default: []].append(Waiter(id: waiterID, continuation: continuation))
                if Task.isCancelled {
                    Task { @MainActor [weak self] in
                        self?.cancelWaiter(key: key, id: waiterID)
                    }
                }
            }
        }, onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelWaiter(key: key, id: waiterID)
            }
        })
    }

    private func cancelWaiter(key: String, id: UUID) {
        guard var list = waiters[key],
              let index = list.firstIndex(where: { $0.id == id }) else {
            return
        }
        let waiter = list.remove(at: index)
        if list.isEmpty {
            waiters[key] = nil
        } else {
            waiters[key] = list
        }
        waiter.continuation.resume(throwing: CancellationError())

        // No caller is waiting any more: stop the network task but keep resume
        // data so the user can continue it later from the downloads list.
        guard waiters[key] == nil else { return }
        if let task = tasks[key] {
            pausingIDs.insert(key)
            task.cancel(byProducingResumeData: { [weak self] resumeData in
                Task { @MainActor in
                    self?.completePause(key: key, resumeData: resumeData)
                }
            })
        } else if activeIDs.contains(key),
                  let index = transfers.firstIndex(where: { $0.id == key }),
                  transfers[index].state == .downloading {
            // A fresh source resolution or resume-data fallback is in flight and
            // has not installed a URLSession task yet. Mark it paused so that
            // pending resolution discards its result instead of starting a task
            // after the caller already cancelled.
            activeIDs.remove(key)
            transfers[index].state = .paused
            transfers[index].progress = nil
            transfers[index].hasResumeData = resumeDataExists(for: key)
            transfers[index].message = transfers[index].hasResumeData
                ? nil
                : "暂停时未能保存续传数据，继续时会重新下载。"
            transfers[index].updatedAt = Date()
            persistTransfers()
        }
    }

    private func resolveWaiters(_ key: String, throwing error: Error?) {
        guard let list = waiters.removeValue(forKey: key) else { return }
        for waiter in list {
            if let error {
                waiter.continuation.resume(throwing: error)
            } else {
                waiter.continuation.resume(returning: ())
            }
        }
    }

    // MARK: - Transfers and resume data

    private func removeTransfer(_ key: String) {
        if let index = transfers.firstIndex(where: { $0.id == key }) {
            transfers.remove(at: index)
        }
        lastProgressPersist[key] = nil
    }

    private func transferExists(_ key: String) -> Bool {
        transfers.contains(where: { $0.id == key })
    }

    private func cancelAllTransfers() {
        let keys = Set(transfers.map(\.id))
        for key in keys {
            removeTask(for: key)
            removeResumeData(for: key)
        }
        for list in waiters.values {
            for waiter in list {
                waiter.continuation.resume(throwing: CancellationError())
            }
        }
        waiters.removeAll()
        activeIDs.removeAll()
        pausingIDs.removeAll()
        usedResumeData.removeAll()
        finalizingIDs.removeAll()
        transfers.removeAll()
        taskKeys.removeAll()
        lastProgressPersist.removeAll()
        persistTransfers()
    }

    private static func resumeData(from error: Error) -> Data? {
        (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
    }

    private func resumeFileName(for key: String) -> String {
        var hash: UInt64 = 1_469_598_103_934_665_603
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return String(format: "%016llx.resume", hash)
    }

    private func resumeFileURL(for key: String) -> URL {
        resumeDirectory.appendingPathComponent(resumeFileName(for: key))
    }

    private func resumeDataExists(for key: String) -> Bool {
        FileManager.default.fileExists(atPath: resumeFileURL(for: key).path)
    }

    private func loadResumeData(for key: String) -> Data? {
        guard let data = try? Data(contentsOf: resumeFileURL(for: key)), !data.isEmpty else {
            return nil
        }
        return data
    }

    private func saveResumeData(_ data: Data, for key: String) {
        do {
            try data.write(to: resumeFileURL(for: key), options: .atomic)
        } catch {
            // The transfer can still be retried from scratch if the resume blob
            // could not be written.
            removeResumeData(for: key)
        }
    }

    private func removeResumeData(for key: String) {
        DiskStore.removeFile(at: resumeFileURL(for: key))
    }

    private func staleResumeFiles() -> [URL] {
        let keep = Set(transfers.map { resumeFileName(for: $0.id) })
        return StorageMaintenance.staleFiles(in: resumeDirectory, keeping: keep)
    }

    private static func fileExtension(for response: HTTPURLResponse, url: URL?) -> String {
        let allowed: Set<String> = ["mp3", "m4a", "flac", "wav", "aac", "ogg", "opus", "mp4"]
        if let fromPath = url?.pathExtension.lowercased(), allowed.contains(fromPath) {
            return fromPath
        }

        let mime = response.mimeType?.lowercased() ?? ""
        if mime.contains("mpeg") || mime.contains("mp3") { return "mp3" }
        if mime.contains("flac") { return "flac" }
        if mime.contains("wav") { return "wav" }
        if mime.contains("aac") { return "aac" }
        if mime.contains("ogg") || mime.contains("opus") { return "ogg" }
        if mime.contains("mp4") || mime.contains("m4a") { return "m4a" }
        return "mp3"
    }
}
