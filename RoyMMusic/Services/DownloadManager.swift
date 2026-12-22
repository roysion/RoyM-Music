import Foundation
import Combine
import Network
import UIKit
import UserNotifications

enum DownloadError: LocalizedError {
    case notDownloadable
    case alreadyDownloaded
    case alreadyDownloading
    case badResponse
    case wifiRequired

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
        case .wifiRequired:
            return "已开启仅 Wi-Fi 下载，正在等待 Wi-Fi 连接，连接后会自动继续。"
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
    var queuedForWiFi: Int = 0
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
    /// Default (in-process) session used when background downloads are disabled
    /// or when a background session cannot be created.
    private let session: URLSession
    /// Background session that keeps transfers running while the app is
    /// suspended. Created once per process; the identifier may only be claimed
    /// once.
    private var backgroundSession: URLSession?
    private let resumeDirectory: URL

    private let networkMonitor = NWPathMonitor()
    private let networkMonitorQueue = DispatchQueue(label: "RoyMMusic.downloads.network")
    private var networkPathInitialized = false
    private var isWiFiPathAvailable = false
    private var queuedForWiFiIDs: Set<String> = []
    /// Observes settings changes that affect queueing (Wi-Fi only downloads).
    private var cancellables = Set<AnyCancellable>()
    /// Task descriptions whose callbacks must be ignored (for example stale
    /// background tasks cancelled while restoring persisted records). Task
    /// identifiers are only unique per session, so the description (which
    /// includes a per-task token) is used instead.
    private var ignoringTaskDescriptions: Set<String> = []
    private var didFinalizeRestoredTransfers = false
    /// Incremented when all transfers are cleared so a late `getAllTasks`
    /// snapshot from launch can no longer resurrect or adopt them.
    private var restoreGeneration = 0
    private var pendingNotificationTitles: [String] = []
    private var notificationFlushTask: Task<Void, Never>?

    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var taskKeys: [Int: String] = [:]
    private var usedResumeData: Set<String> = []
    private var pausingIDs: Set<String> = []
    private var finalizingIDs: Set<String> = []
    private var waiters: [String: [Waiter]] = [:]
    private var lastProgressPersist: [String: Date] = [:]

    private static let resumeRecordsFile = "download-resume.json"
    private static let waitingForWiFiMessage = "已开启「仅 Wi-Fi 下载」，正在等待 Wi-Fi 连接，连接后会自动继续。"
    private static let taskDescriptionPrefix = "roym-download:"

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

        transferDelegate.onProgress = { [weak self] taskIdentifier, taskDescription, _, totalWritten, expected in
            Task { @MainActor [weak self] in
                self?.handleProgress(
                    taskIdentifier: taskIdentifier,
                    taskDescription: taskDescription,
                    totalWritten: totalWritten,
                    expected: expected
                )
            }
        }
        transferDelegate.onComplete = { [weak self, weak transferDelegate] taskIdentifier, taskDescription, stagedURL, response in
            Task { @MainActor [weak self] in
                if let self {
                    await self.handleDownloadFinished(
                        taskIdentifier: taskIdentifier,
                        taskDescription: taskDescription,
                        stagedURL: stagedURL,
                        response: response
                    )
                } else {
                    // The manager is gone; make sure the staged file is not
                    // left behind.
                    DiskStore.removeFile(at: stagedURL)
                }
                transferDelegate?.callbackProcessingFinished()
            }
        }
        transferDelegate.onFailure = { [weak self, weak transferDelegate] taskIdentifier, taskDescription, error, resumeData in
            Task { @MainActor [weak self] in
                self?.handleTaskFailure(
                    taskIdentifier: taskIdentifier,
                    taskDescription: taskDescription,
                    error: error,
                    resumeData: resumeData
                )
                transferDelegate?.callbackProcessingFinished()
            }
        }
        transferDelegate.onBackgroundEventsFinished = { [weak self] in
            Task { @MainActor [weak self] in
                guard self != nil else {
                    BackgroundDownloadEventBridge.shared.eventsDidFinish(appInBackground: true)
                    return
                }
                let appInBackground = UIApplication.shared.applicationState == .background
                BackgroundDownloadEventBridge.shared.eventsDidFinish(appInBackground: appInBackground)
            }
        }

        // Create the background session after the delegate callbacks are wired
        // so events restored from a previous launch are never dropped. If the
        // identifier was already claimed (for example SwiftUI previews creating
        // another manager) fall back to the default session.
        if BackgroundDownloadEventBridge.shared.claimBackgroundSession() {
            let backgroundConfiguration = URLSessionConfiguration.background(
                withIdentifier: DownloadSessionConfig.backgroundIdentifier
            )
            backgroundConfiguration.timeoutIntervalForRequest = 60
            backgroundConfiguration.timeoutIntervalForResource = 60 * 60
            backgroundConfiguration.waitsForConnectivity = true
            backgroundConfiguration.sessionSendsLaunchEvents = true
            backgroundConfiguration.isDiscretionary = false
            let backgroundQueue = OperationQueue()
            backgroundQueue.name = "RoyMMusic.downloads.background"
            backgroundQueue.maxConcurrentOperationCount = 1
            self.backgroundSession = URLSession(
                configuration: backgroundConfiguration,
                delegate: transferDelegate,
                delegateQueue: backgroundQueue
            )
        }

        persistTransfers()

        settings.$settings
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.settingsDidChange()
                }
            }
            .store(in: &cancellables)

        networkMonitor.pathUpdateHandler = { [weak self] path in
            let wifiAvailable = path.status == .satisfied
                && (path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet))
            Task { @MainActor [weak self] in
                self?.handleNetworkPath(wifiAvailable: wifiAvailable)
            }
        }
        networkMonitor.start(queue: networkMonitorQueue)

        restoreSessionTasks()
        resumeQueuedTransfersIfPossible()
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
                case .wifiRequired:
                    // The transfer stays in the downloads list and resumes
                    // automatically once Wi-Fi becomes available.
                    result.queuedForWiFi += 1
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
        if let description = tasks[key]?.taskDescription {
            // Late callbacks from this task must not match a future transfer
            // for the same track, so its unique task token is ignored.
            ignoringTaskDescriptions.insert(description)
        }
        tasks[key]?.cancel()
        removeTask(for: key)
        activeIDs.remove(key)
        pausingIDs.remove(key)
        usedResumeData.remove(key)
        finalizingIDs.remove(key)
        queuedForWiFiIDs.remove(key)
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

        guard canStartNetworkTransfer else {
            queueForWiFi(track)
            throw DownloadError.wifiRequired
        }
        queuedForWiFiIDs.remove(key)
        if settings.settings.downloadNotificationsEnabled {
            DownloadNotificationPresenter.requestAuthorizationIfNeeded()
        }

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
            let task = preferredSession.downloadTask(withResumeData: data)
            install(task, for: key)
            return
        }

        do {
            try await startFreshTask(for: track)
        } catch {
            if let downloadError = error as? DownloadError, case .wifiRequired = downloadError {
                // The network changed while the source URL was being resolved.
                // Keep the transfer queued so it resumes when Wi-Fi returns.
                queueForWiFi(track)
                throw downloadError
            }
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
        guard canStartNetworkTransfer else { throw DownloadError.wifiRequired }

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
        if settings.settings.downloadsWiFiOnly {
            request.allowsCellularAccess = false
        }
        for (key, value) in resolved.headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        transfers[currentIndex].quality = resolved.quality
        usedResumeData.remove(key)
        let task = preferredSession.downloadTask(with: request)
        install(task, for: key)
    }

    private func install(_ task: URLSessionDownloadTask, for key: String) {
        tasks[key] = task
        taskKeys[task.taskIdentifier] = key
        // Background sessions persist taskDescription across app launches, so
        // restored tasks can be mapped back to their persisted transfer record
        // even though URLSession assigns fresh task identifiers after launch.
        // The per-task UUID lets late callbacks from a cancelled task be
        // distinguished from a newer task for the same track.
        task.taskDescription = Self.taskDescription(for: key)
        task.resume()
        persistTransfers()
    }

    private func removeTask(for key: String) {
        guard let task = tasks.removeValue(forKey: key) else { return }
        taskKeys.removeValue(forKey: task.taskIdentifier)
    }

    /// New transfers use the background session when the user enabled
    /// background downloads; otherwise (or if the background session could not
    /// be created) they use the default session.
    private var preferredSession: URLSession {
        if settings.settings.backgroundDownloadsEnabled, let backgroundSession {
            return backgroundSession
        }
        return session
    }

    /// Wi-Fi only downloads wait for a usable Wi-Fi (or wired) path. Before the
    /// first path update we conservatively treat the network as unavailable so
    /// a cellular interface can never slip through.
    private var canStartNetworkTransfer: Bool {
        guard settings.settings.downloadsWiFiOnly else { return true }
        return networkPathInitialized && isWiFiPathAvailable
    }

    /// Puts a transfer on hold until Wi-Fi is available again. The persisted
    /// record and any resume data are kept so it can continue later.
    private func queueForWiFi(_ track: Track) {
        let key = track.identityKey
        activeIDs.remove(key)
        queuedForWiFiIDs.insert(key)
        if let index = transfers.firstIndex(where: { $0.id == key }) {
            transfers[index].state = .paused
            transfers[index].progress = nil
            transfers[index].hasResumeData = resumeDataExists(for: key)
            transfers[index].message = Self.waitingForWiFiMessage
            transfers[index].updatedAt = Date()
        } else {
            transfers.insert(
                DownloadTransfer(
                    track: track,
                    state: .paused,
                    progress: nil,
                    message: Self.waitingForWiFiMessage
                ),
                at: 0
            )
        }
        // Any in-flight async caller (for example a batch download) should not
        // stay suspended while the transfer waits for Wi-Fi; the transfer itself
        // stays queued and resumes later.
        resolveWaiters(key, throwing: DownloadError.wifiRequired)
        persistTransfers()
    }

    private func handleNetworkPath(wifiAvailable: Bool) {
        networkPathInitialized = true
        isWiFiPathAvailable = wifiAvailable
        resumeQueuedTransfersIfPossible()
    }

    private func settingsDidChange() {
        // Turning Wi-Fi only off (or enabling background downloads) may make
        // queued transfers eligible to start again.
        resumeQueuedTransfersIfPossible()
    }

    private func resumeQueuedTransfersIfPossible() {
        guard canStartNetworkTransfer, !queuedForWiFiIDs.isEmpty else { return }
        let queuedKeys = queuedForWiFiIDs
        for key in queuedKeys {
            guard let transfer = transfers.first(where: { $0.id == key }) else {
                queuedForWiFiIDs.remove(key)
                continue
            }
            guard !isDownloaded(transfer.track) else {
                queuedForWiFiIDs.remove(key)
                continue
            }
            if transfer.state == .downloading || activeIDs.contains(key) {
                // Already running again.
                queuedForWiFiIDs.remove(key)
                continue
            }
            guard transfer.track.kind == .remote else {
                queuedForWiFiIDs.remove(key)
                continue
            }
            queuedForWiFiIDs.remove(key)
            let track = transfer.track
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await self.beginDownload(track, allowResumeData: true)
                } catch {
                    // If Wi-Fi dropped again, beginDownload re-queues the
                    // transfer. Other errors are recorded on the transfer.
                }
            }
        }
    }

    /// Reconnects to background tasks that survived an app relaunch and maps
    /// them back to their persisted transfer records. Must run once at launch.
    private func restoreSessionTasks() {
        guard let backgroundSession else {
            finalizeRestoredTransfers()
            return
        }
        let generation = restoreGeneration
        backgroundSession.getAllTasks { [weak self] restoredTasks in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard generation == self.restoreGeneration else {
                    // All transfers were cleared while the snapshot was in
                    // flight. Cancel the stale tasks instead of adopting them.
                    self.cancelTasksAsStale(restoredTasks)
                    return
                }
                self.adoptRestoredTasks(restoredTasks)
                self.finalizeRestoredTransfers()
            }
        }
    }

    private func cancelTasksAsStale(_ staleTasks: [URLSessionTask]) {
        for task in staleTasks {
            if let description = task.taskDescription {
                ignoringTaskDescriptions.insert(description)
            }
            task.cancel()
        }
    }

    private func adoptRestoredTasks(_ restoredTasks: [URLSessionTask]) {
        for task in restoredTasks {
            let description = task.taskDescription
            let key = Self.transferKey(fromTaskDescription: description)
            guard let description, let key, transferExists(key) else {
                // No matching persisted record: cancel so the stale task does
                // not keep running or deliver unusable callbacks.
                if let description {
                    ignoringTaskDescriptions.insert(description)
                }
                task.cancel()
                continue
            }
            if tasks[key] != nil {
                // Duplicate task for the same record; keep the one in use and
                // drop the extra without letting its callbacks overwrite state.
                ignoringTaskDescriptions.insert(description)
                task.cancel()
                continue
            }
            guard let downloadTask = task as? URLSessionDownloadTask,
                  let index = transfers.firstIndex(where: { $0.id == key }),
                  transfers[index].state == .downloading else {
                // The record is paused/failed (or the task type is unexpected).
                // Ignore its callbacks rather than overwrite the visible state.
                ignoringTaskDescriptions.insert(description)
                task.cancel()
                continue
            }
            tasks[key] = downloadTask
            taskKeys[downloadTask.taskIdentifier] = key
            activeIDs.insert(key)
        }
    }

    /// Records still marked `.downloading` whose background task did not
    /// survive (or when no background session exists) return to the paused or
    /// failed state shown by the downloads UI.
    private func finalizeRestoredTransfers() {
        guard !didFinalizeRestoredTransfers else { return }
        didFinalizeRestoredTransfers = true
        for index in transfers.indices where transfers[index].state == .downloading {
            let key = transfers[index].id
            guard tasks[key] == nil else { continue }
            activeIDs.remove(key)
            let hasData = resumeDataExists(for: key)
            transfers[index].progress = nil
            if hasData {
                transfers[index].state = .paused
            } else {
                transfers[index].state = .failed
                transfers[index].message = "上次下载被中断，点击重试会重新下载。"
            }
            transfers[index].hasResumeData = hasData
            transfers[index].updatedAt = Date()
        }
        persistTransfers()
    }

    /// Builds a task description that survives app launches and is unique per
    /// task. The transfer key is base64-encoded so track titles/artists with
    /// arbitrary characters cannot break parsing.
    private static func taskDescription(for key: String) -> String {
        let encoded = Data(key.utf8).base64EncodedString()
        return taskDescriptionPrefix + encoded + ":" + UUID().uuidString
    }

    /// Extracts the transfer key from a persisted task description. Tasks
    /// created by earlier builds (plain identity key) are still understood.
    private static func transferKey(fromTaskDescription description: String?) -> String? {
        guard let description, !description.isEmpty else { return nil }
        guard description.hasPrefix(taskDescriptionPrefix) else {
            return description
        }
        let remainder = description.dropFirst(taskDescriptionPrefix.count)
        guard let separator = remainder.lastIndex(of: ":") else { return nil }
        guard let data = Data(base64Encoded: String(remainder[..<separator])),
              let key = String(data: data, encoding: .utf8),
              !key.isEmpty else {
            return nil
        }
        return key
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
            if state == .paused, !hasData, message == nil {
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
            if state == .downloading {
                // May still be running in the background session. It is
                // finalized once getAllTasks has been reconciled.
                activeIDs.insert(key)
            } else if state == .paused, message == Self.waitingForWiFiMessage {
                // Preserve the Wi-Fi wait queue across app launches so these
                // transfers continue automatically when Wi-Fi is available.
                queuedForWiFiIDs.insert(key)
            }
        }
        transfers = restored.sorted { $0.updatedAt > $1.updatedAt }
    }

    // MARK: - URLSession callbacks

    /// Resolves the transfer key for a URLSession callback. Background sessions
    /// assign new task identifiers after relaunch, so `taskDescription` (which
    /// persists) is authoritative whenever it is present.
    private func resolveKey(taskIdentifier: Int, taskDescription: String?) -> String? {
        if let taskDescription {
            if ignoringTaskDescriptions.contains(taskDescription) { return nil }
            guard let key = Self.transferKey(fromTaskDescription: taskDescription),
                  transferExists(key) else {
                return nil
            }
            taskKeys[taskIdentifier] = key
            return key
        }
        return taskKeys[taskIdentifier]
    }

    private func handleProgress(
        taskIdentifier: Int,
        taskDescription: String?,
        totalWritten: Int64,
        expected: Int64
    ) {
        guard let key = resolveKey(taskIdentifier: taskIdentifier, taskDescription: taskDescription),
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
        taskDescription: String?,
        stagedURL: URL,
        response: URLResponse?
    ) async {
        if let taskDescription, ignoringTaskDescriptions.remove(taskDescription) != nil {
            taskKeys.removeValue(forKey: taskIdentifier)
            DiskStore.removeFile(at: stagedURL)
            return
        }
        guard let key = resolveKey(taskIdentifier: taskIdentifier, taskDescription: taskDescription) else {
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
        queueCompletionNotification(for: track)
    }

    private func handleTaskFailure(
        taskIdentifier: Int,
        taskDescription: String?,
        error: Error,
        resumeData: Data?
    ) {
        if let taskDescription, ignoringTaskDescriptions.remove(taskDescription) != nil {
            taskKeys.removeValue(forKey: taskIdentifier)
            return
        }
        guard let key = resolveKey(taskIdentifier: taskIdentifier, taskDescription: taskDescription) else {
            taskKeys.removeValue(forKey: taskIdentifier)
            return
        }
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
                if let downloadError = error as? DownloadError, case .wifiRequired = downloadError {
                    self.queueForWiFi(track)
                } else {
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

    // MARK: - Completion notifications

    /// Coalesces completions that happen close together into a single local
    /// notification so a large batch does not flood Notification Center.
    private func queueCompletionNotification(for track: Track) {
        guard settings.settings.downloadNotificationsEnabled else { return }
        if !pendingNotificationTitles.contains(track.title) {
            pendingNotificationTitles.append(track.title)
        }
        // When the app is not active the completion handler may suspend us at
        // any moment, so post immediately. While the app is active, coalesce
        // quick completions (for example a large batch) into one notification.
        if UIApplication.shared.applicationState != .active {
            flushCompletionNotifications()
            return
        }
        guard notificationFlushTask == nil else { return }
        notificationFlushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            self?.flushCompletionNotifications()
        }
    }

    private func flushCompletionNotifications() {
        notificationFlushTask = nil
        let titles = pendingNotificationTitles
        pendingNotificationTitles.removeAll()
        guard !titles.isEmpty, settings.settings.downloadNotificationsEnabled else { return }
        DownloadNotificationPresenter.postCompleted(titles: titles)
    }

    private func cancelPendingNotifications() {
        notificationFlushTask?.cancel()
        notificationFlushTask = nil
        pendingNotificationTitles.removeAll()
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
        queuedForWiFiIDs.remove(key)
    }

    private func transferExists(_ key: String) -> Bool {
        transfers.contains(where: { $0.id == key })
    }

    private func cancelAllTransfers() {
        let keys = Set(transfers.map(\.id))
        let cancelledTaskDescriptions = Set(tasks.values.compactMap(\.taskDescription))
        for task in tasks.values {
            task.cancel()
        }
        tasks.removeAll()
        taskKeys.removeAll()
        for key in keys {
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
        queuedForWiFiIDs.removeAll()
        ignoringTaskDescriptions.formUnion(cancelledTaskDescriptions)
        restoreGeneration += 1
        lastProgressPersist.removeAll()
        cancelPendingNotifications()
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

/// Local notification policy for completed downloads. Authorization is
/// requested lazily only when notifications are enabled, and denial never
/// affects the download itself.
enum DownloadNotificationPresenter {
    private static let completionIdentifier = "com.roym.music.downloads.completed"

    static func requestAuthorizationIfNeeded() {
        // `UNUserNotificationCenter.current()` requires a real app bundle.
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    static func postCompleted(titles: [String]) {
        guard Bundle.main.bundleIdentifier != nil, !titles.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                deliver(titles: titles, to: center)
            case .notDetermined:
                center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                    guard granted else { return }
                    deliver(titles: titles, to: center)
                }
            case .denied:
                break
            @unknown default:
                break
            }
        }
    }

    private static func deliver(titles: [String], to center: UNUserNotificationCenter) {
        let content = UNMutableNotificationContent()
        content.title = "下载完成"
        if titles.count == 1, let title = titles.first {
            content.body = "《\(title)》已下载完成，可离线收听。"
        } else {
            content.body = "《\(titles.first ?? "")》等 \(titles.count) 首歌曲已下载完成。"
        }
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: completionIdentifier,
            content: content,
            trigger: nil
        )
        center.add(request, withCompletionHandler: nil)
    }
}
