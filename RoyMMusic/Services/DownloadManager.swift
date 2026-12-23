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
    case lowPower

    var errorDescription: String? {
        switch self {
        case .notDownloadable:
            return String(localized: "只有线上音源的歌曲可以下载，内置与本地曲目已经离线可用。")
        case .alreadyDownloaded:
            return String(localized: "这首歌已经下载过了。")
        case .alreadyDownloading:
            return String(localized: "这首歌正在下载中。")
        case .badResponse:
            return String(localized: "服务器没有返回有效的音频文件。")
        case .wifiRequired:
            return String(
                localized: "已开启仅 Wi-Fi 下载，正在等待 Wi-Fi 连接，连接后会自动继续。"
            )
        case .lowPower:
            return String(
                localized: "已开启「低电量暂停下载」，低电量模式期间不会开始新下载，退出低电量模式后会自动继续。"
            )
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
    var queuedForLowPower: Int = 0
    /// Failures that were transient and are already scheduled for an automatic
    /// retry. These items also appear in `failed` so older UI keeps reporting
    /// them; new UI can offer "retrying" wording via this count.
    var queuedForRetry: Int = 0
    var isCancelled: Bool = false
}

enum DownloadTransferState: String, Codable, Sendable {
    case downloading
    case paused
    case failed
}

/// Why a queued transfer is on hold instead of running. Persisted together
/// with the transfer record so queued Wi-Fi and Low Power Mode downloads can
/// be recognized after a relaunch without depending only on the UI message.
enum TransferHoldReason: String, Codable, Sendable {
    case wifi
    case lowPower

    var message: String {
        switch self {
        case .wifi:
            return String(
                localized: "已开启「仅 Wi-Fi 下载」，正在等待 Wi-Fi 连接，连接后会自动继续。"
            )
        case .lowPower:
            return String(
                localized: "已开启「低电量暂停下载」，低电量模式期间不会开始新下载，退出低电量模式后会自动继续。"
            )
        }
    }

    var downloadError: DownloadError {
        switch self {
        case .wifi: return .wifiRequired
        case .lowPower: return .lowPower
        }
    }
}

extension DownloadError {
    var holdReason: TransferHoldReason? {
        switch self {
        case .wifiRequired: return .wifi
        case .lowPower: return .lowPower
        default: return nil
        }
    }
}

/// HTTP failure that keeps the status code so the retry policy can tell
/// transient server errors from permanent client errors.
private struct DownloadHTTPStatusError: LocalizedError, Sendable {
    let statusCode: Int

    var errorDescription: String? {
        String(localized: "服务器返回 HTTP \(statusCode)。")
    }
}

enum DownloadFailureKind {
    case transient
    case permanent
}

/// Bounded retry/backoff, prefetch and batch-concurrency limits for downloads.
enum DownloadRetryPolicy {
    /// Automatic retries after the first failed attempt. A manual retry
    /// resets this budget, so a user action always gets a fresh chance.
    static let maxAutomaticRetries = 4
    static let baseDelay: TimeInterval = 5
    static let maxDelay: TimeInterval = 60
    static let jitterRange: ClosedRange<Double> = 0.8...1.2
    /// Source URLs are short-lived, so a pre-resolved URL older than this is
    /// discarded and resolved again instead of being used for a download.
    static let preparedResolutionTTL: TimeInterval = 180
    /// Pending items prepared ahead per batch, and how many source resolutions
    /// may run at once while preparing them.
    static let prefetchWindowPerBatch = 8
    static let prefetchConcurrency = 2
    static let foregroundBatchConcurrency = 1
    /// Batch tasks allowed to be in the background URL session at once. These
    /// keep running while the app is suspended and are refilled as callbacks
    /// wake the app.
    static let backgroundBatchConcurrency = 4

    static func retryDelay(forAttempt attempt: Int) -> TimeInterval {
        let exponent = max(0, attempt - 1)
        let base = baseDelay * pow(2, Double(exponent))
        return min(maxDelay, base) * Double.random(in: jitterRange)
    }

    /// Classifies a failure as transient (worth a bounded automatic retry) or
    /// permanent (the user must act, or the source itself is unusable).
    static func classification(of error: Error) -> DownloadFailureKind {
        if error is CancellationError { return .permanent }
        if let http = error as? DownloadHTTPStatusError {
            return isTransient(statusCode: http.statusCode) ? .transient : .permanent
        }
        if let urlError = error as? URLError {
            return classification(of: urlError.code)
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            return classification(ofRawCode: nsError.code)
        }
        if let sourceError = error as? SourceClientError {
            switch sourceError {
            case .invalidURL, .noEnabledMirrors:
                return .permanent
            case .badStatus(let code):
                return isTransient(statusCode: code) ? .transient : .permanent
            case .invalidJSON, .missingItems, .emptyResponse, .emptyStreamURL, .allMirrorsFailed:
                return .transient
            case .invalidPayload(let message):
                return containsTransientHint(message) ? .transient : .permanent
            }
        }
        if let streamError = error as? PlaybackStreamError {
            switch streamError {
            case .unavailable(let detail):
                return containsTransientHint(detail) ? .transient : .permanent
            }
        }
        if error is DownloadError { return .permanent }
        return containsTransientHint(error.localizedDescription) ? .transient : .permanent
    }

    private static func isTransient(statusCode: Int) -> Bool {
        statusCode == 408 || statusCode == 425 || statusCode == 429
            || (500...599).contains(statusCode)
    }

    private static func classification(of code: URLError.Code) -> DownloadFailureKind {
        classification(ofRawCode: code.rawValue)
    }

    private static func classification(ofRawCode code: Int) -> DownloadFailureKind {
        let transientCodes: Set<Int> = [
            URLError.timedOut.rawValue,
            URLError.cannotFindHost.rawValue,
            URLError.cannotConnectToHost.rawValue,
            URLError.networkConnectionLost.rawValue,
            URLError.dnsLookupFailed.rawValue,
            URLError.notConnectedToInternet.rawValue,
            URLError.resourceUnavailable.rawValue,
            URLError.badServerResponse.rawValue,
            URLError.zeroByteResource.rawValue,
            URLError.cannotDecodeRawData.rawValue,
            URLError.cannotDecodeContentData.rawValue,
            URLError.cannotParseResponse.rawValue,
            URLError.secureConnectionFailed.rawValue,
            URLError.internationalRoamingOff.rawValue,
            URLError.callIsActive.rawValue,
            URLError.dataNotAllowed.rawValue,
            URLError.cannotLoadFromNetwork.rawValue,
            URLError.backgroundSessionWasDisconnected.rawValue,
            URLError.downloadDecodingFailedMidStream.rawValue,
            URLError.downloadDecodingFailedToComplete.rawValue,
        ]
        return transientCodes.contains(code) ? .transient : .permanent
    }

    /// Source resolution wraps network errors in `SourceClientError.invalidPayload`,
    /// so fall back to well-known transient phrases for those wrapped errors.
    private static func containsTransientHint(_ text: String) -> Bool {
        let lower = text.lowercased()
        let hints = [
            "timed out", "timeout", "超时", "offline", "not connected", "network connection",
            "网络", "无法连接", "连接失败", "connection reset", "connection lost", "dns",
            "temporarily", "暂时", "http 408", "http 425", "http 429", "http 500", "http 502",
            "http 503", "http 504", "http 5", "server error",
        ]
        return hints.contains { lower.contains($0) }
    }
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
    /// Set while the transfer waits for Wi-Fi or for Low Power Mode to end.
    var holdReason: TransferHoldReason?
    var hasResumeData: Bool = false
    var updatedAt: Date = Date()
    /// Number of automatic retries already scheduled for this failure chain.
    /// Reset by a manual retry or when the transfer completes.
    var retryAttempt: Int = 0
    /// When the next automatic retry should run. Persisted so a relaunch can
    /// schedule it again without relying on an in-memory timer.
    var nextRetryAt: Date?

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
    private var queuedForLowPowerIDs: Set<String> = []
    /// Observes settings and system state changes that affect queueing.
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
    private var pendingFailureTitles: [String] = []
    private var failureNotificationFlushTask: Task<Void, Never>?

    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var taskKeys: [Int: String] = [:]
    private var usedResumeData: Set<String> = []
    private var pausingIDs: Set<String> = []
    private var finalizingIDs: Set<String> = []
    private var waiters: [String: [Waiter]] = [:]
    private var lastProgressPersist: [String: Date] = [:]
    /// Persistent batch queues keyed by batch id, plus the live result/waiter
    /// for a batch started in this process. Pending batch items are stored in
    /// order so they can be resumed after suspension or a relaunch.
    private var batchRecords: [UUID: BatchRecord] = [:]
    private var batchRuns: [UUID: BatchRun] = [:]
    /// Failed items detached from a still-running batch whose automatic retry is
    /// armed. Cancelling that batch disarms them; finishing it leaves them in
    /// the failure queue.
    private var detachedBatchFailures: [UUID: Set<String>] = [:]
    /// In-memory automatic-retry timers keyed by transfer key. The schedule
    /// itself (`retryAttempt`/`nextRetryAt`) is persisted with the transfer.
    private var retryTasks: [String: Task<Void, Never>] = [:]
    /// Source URLs resolved ahead of time for pending batch items, keyed by
    /// track identity. Bounded by `prefetchWindowPerBatch`/`prefetchConcurrency`.
    private var preparedResolutions: [String: PreparedResolution] = [:]
    private var inFlightResolutionIDs: Set<UUID> = []

    private static let resumeRecordsFile = "download-resume.json"
    private static let batchRecordsFile = "download-batches.json"
    private static let waitingForWiFiMessage = TransferHoldReason.wifi.message
    private static let waitingForLowPowerMessage = TransferHoldReason.lowPower.message
    private static let taskDescriptionPrefix = "roym-download:"

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
    }

    private struct BatchItemRecord: Codable {
        var track: Track
        /// True once the item has been handed to the transfer layer. The
        /// transfer record itself tracks its state (downloading/paused/failed).
        var isRunning: Bool = false
    }

    private struct BatchRecord: Codable {
        var id: UUID
        var createdAt: Date
        var items: [BatchItemRecord]
    }

    private struct PreparedResolution {
        let id: UUID
        let task: Task<ResolvedPlayback, Error>
        let createdAt: Date
        let quality: AudioQuality
    }

    @MainActor
    private final class BatchRun {
        var result: BatchDownloadResult
        var continuation: CheckedContinuation<BatchDownloadResult, Never>?
        var isFinished = false

        init(result: BatchDownloadResult) {
            self.result = result
        }
    }

    private enum BatchItemOutcome {
        case completed(Track)
        case skippedDownloaded
        case skippedDownloading
        case unsupported
        case queuedForWiFi
        case queuedForLowPower
        case queuedForRetry(String)
        case failed(String)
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
        var holdReason: TransferHoldReason? = nil
        var retryAttempt: Int? = nil
        var nextRetryAt: Date? = nil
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
        loadBatchRecords()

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
                await self?.handleTaskFailure(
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
                guard let self else {
                    BackgroundDownloadEventBridge.shared.eventsDidFinish(appInBackground: true)
                    return
                }
                // A background wake is also a chance to notice that Low Power
                // Mode / Wi-Fi now allow queued downloads to continue.
                self.resumeQueuedTransfersIfPossible()
                // Keep the persisted batch queue moving and prepare the next
                // items while the background wake still has execution time.
                self.pumpAllBatches()
                self.pumpPrefetch()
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

        NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.lowPowerModeDidChange()
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.applicationDidEnterBackground()
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.applicationDidBecomeActive()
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

    /// Failed transfers kept as the persisted failure queue. Transient failures
    /// may still have an automatic retry armed (`nextRetryAt != nil`).
    var failedTransfers: [DownloadTransfer] {
        transfers.filter { $0.state == .failed }
    }

    var failedTransferCount: Int {
        failedTransfers.count
    }

    /// Failed transfers with an automatic retry still scheduled.
    var retryPendingTransferCount: Int {
        transfers.filter { $0.state == .failed && $0.nextRetryAt != nil }.count
    }

    /// Retries every failed transfer immediately, resetting its automatic
    /// retry budget. Safe to call while retries are already scheduled.
    func retryAllFailedDownloads() {
        let failed = transfers
            .filter { $0.state == .failed }
            .sorted { $0.updatedAt < $1.updatedAt }
        for transfer in failed {
            resumeDownload(transfer.track)
        }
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

    /// Downloads the requested remote tracks as a durable batch. The pending
    /// order is persisted so the queue survives suspension and relaunches and
    /// continues automatically. While the app is active, upcoming items are
    /// pre-resolved with bounded concurrency; while it is in the background a
    /// bounded number of those prepared items are queued in the background
    /// URLSession so they continue during suspension. Foreground items still
    /// run one at a time. Already downloaded/downloading items are skipped when
    /// their turn comes. Pausing a transfer leaves the batch waiting on that
    /// item, matching the single-download API. Transient failures are detached
    /// from the queue into the persisted failure queue with a bounded automatic
    /// retry, so the remaining items can keep going.
    func downloadBatch(_ tracks: [Track]) async -> BatchDownloadResult {
        var result = BatchDownloadResult()
        var seen = Set<String>()
        var queued: [Track] = []

        if Task.isCancelled {
            result.isCancelled = true
            return result
        }

        for track in tracks {
            if Task.isCancelled {
                result.isCancelled = true
                return result
            }
            guard seen.insert(track.identityKey).inserted else { continue }
            guard track.kind == .remote else {
                result.unsupported += 1
                continue
            }
            queued.append(track)
        }
        guard !queued.isEmpty else { return result }

        let id = UUID()
        let record = BatchRecord(
            id: id,
            createdAt: Date(),
            items: queued.map { BatchItemRecord(track: $0) }
        )
        batchRecords[id] = record
        persistBatches()
        let run = BatchRun(result: result)
        batchRuns[id] = run

        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { (continuation: CheckedContinuation<BatchDownloadResult, Never>) in
                guard !run.isFinished else {
                    continuation.resume(returning: run.result)
                    return
                }
                run.continuation = continuation
                kickBatchPump(id)
            }
        }, onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelBatch(id)
            }
        })
    }

    // MARK: - Persistent batch queue

    /// While the app is in the background a bounded number of already-prepared
    /// items are kept in the background URLSession so transfers continue during
    /// suspension. Foreground batches stay sequential to keep the UI smooth.
    private var batchConcurrencyLimit: Int {
        guard settings.settings.backgroundDownloadsEnabled,
              backgroundSession != nil,
              UIApplication.shared.applicationState == .background else {
            return DownloadRetryPolicy.foregroundBatchConcurrency
        }
        return DownloadRetryPolicy.backgroundBatchConcurrency
    }

    private func kickBatchPump(_ id: UUID) {
        guard batchRecords[id] != nil, batchRuns[id] != nil else { return }
        Task { @MainActor [weak self] in
            await self?.pumpBatch(id)
            self?.pumpPrefetch()
        }
    }

    private func pumpAllBatches() {
        let ids = batchRecords.keys.sorted { lhs, rhs in
            (batchRecords[lhs]?.createdAt ?? .distantPast) <
                (batchRecords[rhs]?.createdAt ?? .distantPast)
        }
        for id in ids {
            kickBatchPump(id)
        }
    }

    /// Starts pending batch items until the concurrency limit is reached. The
    /// loop only awaits source resolution/URLSession enqueueing; actual
    /// completion is delivered by the transfer callbacks, which pump again.
    private func pumpBatch(_ id: UUID) async {
        while true {
            guard var record = batchRecords[id] else { return }
            if record.items.isEmpty {
                finishBatch(id)
                return
            }

            let running = record.items.filter(\.isRunning)
            if running.contains(where: { isBatchTransferOnHold($0.track) }) {
                // A user-paused (or not yet reported failed) running item blocks
                // advancing the queue. Failure callbacks detach their item and
                // pump again.
                return
            }
            if running.count >= batchConcurrencyLimit { return }

            guard let index = record.items.firstIndex(where: { !$0.isRunning }) else {
                return
            }
            let track = record.items[index].track

            if isDownloaded(track) {
                record.items.remove(at: index)
                batchRecords[id] = record
                applyBatchOutcome(.skippedDownloaded, to: id)
                persistBatches()
                continue
            }
            if isDownloading(track) {
                record.items.remove(at: index)
                batchRecords[id] = record
                applyBatchOutcome(.skippedDownloading, to: id)
                persistBatches()
                continue
            }

            record.items[index].isRunning = true
            batchRecords[id] = record
            persistBatches()

            do {
                try await beginDownload(track, allowResumeData: true)
                guard batchRecords[id] != nil else {
                    // The batch was cancelled/cleared while the source URL was
                    // being resolved. Do not let the freshly created transfer
                    // run outside a cancelled batch.
                    pauseDownload(track)
                    return
                }
            } catch {
                handleBatchStartFailure(id: id, track: track, error: error)
                guard batchRecords[id] != nil else { return }
            }
        }
    }

    private func isBatchTransferOnHold(_ track: Track) -> Bool {
        guard let transfer = transfers.first(where: { $0.id == track.identityKey }) else {
            return false
        }
        return transfer.state == .paused || transfer.state == .failed
    }

    private func handleBatchStartFailure(id: UUID, track: Track, error: Error) {
        guard var record = batchRecords[id],
              let index = record.items.firstIndex(where: {
                  $0.isRunning && $0.track.identityKey == track.identityKey
              }) else {
            return
        }
        record.items.remove(at: index)
        batchRecords[id] = record

        // A transient failure leaves a failed transfer with an automatic retry
        // armed. The batch item itself is detached so the rest of the queue can
        // continue while the retry runs independently.
        if transfers.first(where: { $0.id == track.identityKey })?.nextRetryAt != nil {
            detachedBatchFailures[id, default: []].insert(track.identityKey)
            applyBatchOutcome(
                .queuedForRetry("《\(track.title)》：\(error.localizedDescription)"),
                to: id
            )
            persistBatches()
            return
        }

        let outcome: BatchItemOutcome
        if let downloadError = error as? DownloadError {
            switch downloadError {
            case .alreadyDownloaded:
                outcome = .skippedDownloaded
            case .alreadyDownloading:
                outcome = .skippedDownloading
            case .notDownloadable:
                outcome = .unsupported
            case .wifiRequired:
                // The transfer stays in the downloads list and resumes
                // automatically once Wi-Fi becomes available again.
                outcome = .queuedForWiFi
            case .lowPower:
                outcome = .queuedForLowPower
            case .badResponse:
                outcome = .failed("《\(track.title)》：\(downloadError.localizedDescription)")
            }
        } else if error is CancellationError {
            outcome = .failed(String(localized: "《\(track.title)》：下载已取消。"))
        } else {
            outcome = .failed("《\(track.title)》：\(error.localizedDescription)")
        }
        applyBatchOutcome(outcome, to: id)
        persistBatches()
    }

    private func batchIDRunning(_ key: String) -> UUID? {
        for (id, record) in batchRecords {
            if record.items.contains(where: { $0.isRunning && $0.track.identityKey == key }) {
                return id
            }
        }
        return nil
    }

    /// Called after a URLSession transfer for a batch item saved its file. The
    /// next pending item is started before the background event bridge releases
    /// UIKit's completion handler, so the system can keep the queue moving while
    /// the app is suspended.
    private func batchTransferDidComplete(key: String, track: Track) async {
        guard let id = batchIDRunning(key) else { return }
        await endBatchItem(id: id, key: key, outcome: .completed(track))
    }

    /// Called after a batch item reached a permanent failure (after any
    /// resume-data fallback). The failed transfer stays in the downloads list
    /// for manual retry while the rest of the batch continues.
    private func batchTransferDidFail(key: String, error: Error, willRetry: Bool) async {
        guard let id = batchIDRunning(key),
              let track = batchRecords[id]?.items.first(where: {
                  $0.isRunning && $0.track.identityKey == key
              })?.track else {
            return
        }
        let message = "《\(track.title)》：\(error.localizedDescription)"
        if willRetry {
            detachedBatchFailures[id, default: []].insert(key)
        }
        await endBatchItem(
            id: id,
            key: key,
            outcome: willRetry ? .queuedForRetry(message) : .failed(message)
        )
    }

    private func endBatchItem(id: UUID, key: String, outcome: BatchItemOutcome) async {
        guard var record = batchRecords[id],
              let index = record.items.firstIndex(where: {
                  $0.isRunning && $0.track.identityKey == key
              }) else {
            return
        }
        record.items.remove(at: index)
        batchRecords[id] = record
        applyBatchOutcome(outcome, to: id)
        persistBatches()
        await pumpBatch(id)
        pumpPrefetch()
    }

    private func applyBatchOutcome(_ outcome: BatchItemOutcome, to id: UUID) {
        guard let run = batchRuns[id] else { return }
        switch outcome {
        case .completed(let track):
            run.result.completed.append(track)
        case .skippedDownloaded:
            run.result.skippedDownloaded += 1
        case .skippedDownloading:
            run.result.skippedDownloading += 1
        case .unsupported:
            run.result.unsupported += 1
        case .queuedForWiFi:
            run.result.queuedForWiFi += 1
        case .queuedForLowPower:
            run.result.queuedForLowPower += 1
        case .queuedForRetry(let message):
            // Keep `failed` populated for compatibility with existing UI, and
            // additionally surface the automatic retry count to newer UI.
            run.result.failed.append(message)
            run.result.queuedForRetry += 1
        case .failed(let message):
            run.result.failed.append(message)
        }
    }

    private func finishBatch(_ id: UUID) {
        guard let record = batchRecords[id], record.items.isEmpty else { return }
        batchRecords.removeValue(forKey: id)
        detachedBatchFailures.removeValue(forKey: id)
        persistBatches()
        // Drop any source URLs prepared for this batch but never consumed.
        pumpPrefetch()
        guard let run = batchRuns[id] else { return }
        completeBatchRun(id: id, result: run.result)
    }

    private func completeBatchRun(id: UUID, result: BatchDownloadResult) {
        guard let run = batchRuns.removeValue(forKey: id), !run.isFinished else { return }
        run.isFinished = true
        run.result = result
        let continuation = run.continuation
        run.continuation = nil
        continuation?.resume(returning: result)
    }

    /// Cancels the caller-facing batch and pauses any item that was already
    /// started. Pending items are dropped, matching the old sequential loop:
    /// cancelling the current item stopped the rest of the batch.
    private func cancelBatch(_ id: UUID) {
        guard let run = batchRuns[id], !run.isFinished else { return }
        run.result.isCancelled = true
        let record = batchRecords.removeValue(forKey: id)
        persistBatches()
        if let record {
            for item in record.items {
                let key = item.track.identityKey
                if item.isRunning {
                    pauseDownload(item.track)
                }
                // Also disarm retries for items whose failure callback raced
                // with this cancellation and has not been detached yet.
                if transfers.first(where: { $0.id == key })?.state == .failed {
                    cancelAutomaticRetry(for: key)
                }
            }
        }
        for key in detachedBatchFailures.removeValue(forKey: id) ?? [] {
            guard let transfer = transfers.first(where: { $0.id == key }) else { continue }
            switch transfer.state {
            case .failed:
                cancelAutomaticRetry(for: key)
            case .downloading:
                // An automatic retry already started; pause it so the cancelled
                // batch does not keep downloading. Resume data is preserved.
                pauseDownload(transfer.track)
            case .paused:
                break
            }
        }
        completeBatchRun(id: id, result: run.result)
        pumpPrefetch()
    }

    private func cancelBatchContainingRunningItem(_ key: String) {
        for id in Array(batchRecords.keys) {
            guard let record = batchRecords[id] else { continue }
            if record.items.contains(where: { $0.isRunning && $0.track.identityKey == key }) {
                cancelBatch(id)
            }
        }
    }

    private func cancelAllBatches() {
        for id in Array(batchRuns.keys) {
            guard let run = batchRuns[id], !run.isFinished else { continue }
            run.result.isCancelled = true
            completeBatchRun(id: id, result: run.result)
        }
        batchRecords.removeAll()
        detachedBatchFailures.removeAll()
        persistBatches()
        cancelAllPreparedResolutions()
    }

    private func persistBatches() {
        if batchRecords.isEmpty {
            DiskStore.remove(Self.batchRecordsFile)
        } else {
            let ordered = batchRecords.values.sorted { $0.createdAt < $1.createdAt }
            DiskStore.save(ordered, to: Self.batchRecordsFile)
        }
    }

    private func loadBatchRecords() {
        guard let records = DiskStore.load([BatchRecord].self, from: Self.batchRecordsFile) else {
            return
        }
        var loadedRecords: [UUID: BatchRecord] = [:]
        var loadedRuns: [UUID: BatchRun] = [:]
        for record in records {
            guard loadedRecords[record.id] == nil else { continue }
            var seen = Set<String>()
            var items: [BatchItemRecord] = []
            for item in record.items where item.track.kind == .remote {
                guard seen.insert(item.track.identityKey).inserted else { continue }
                items.append(item)
            }
            guard !items.isEmpty else { continue }
            var cleaned = record
            cleaned.items = items
            loadedRecords[record.id] = cleaned
            loadedRuns[record.id] = BatchRun(result: BatchDownloadResult())
        }
        batchRecords = loadedRecords
        batchRuns = loadedRuns
    }

    // MARK: - Source pre-resolution for pending batches

    /// Resolves upcoming pending batch items while the app still has execution
    /// time, with bounded concurrency, so a background URLSession can be filled
    /// with already-resolved tasks before suspension. Resolved URLs are used
    /// only briefly and are re-resolved once stale.
    private func pumpPrefetch() {
        guard settings.settings.backgroundDownloadsEnabled,
              backgroundSession != nil else {
            cancelAllPreparedResolutions()
            return
        }
        let quality = settings.settings.preferredQuality
        let now = Date()
        let pendingKeys = Set(batchRecords.values.flatMap { record in
            record.items.filter { !$0.isRunning }.map { $0.track.identityKey }
        })
        for key in Array(preparedResolutions.keys) {
            guard let prepared = preparedResolutions[key] else { continue }
            let expired = now.timeIntervalSince(prepared.createdAt)
                > DownloadRetryPolicy.preparedResolutionTTL
            if expired || prepared.quality != quality || !pendingKeys.contains(key) {
                prepared.task.cancel()
                preparedResolutions.removeValue(forKey: key)
                inFlightResolutionIDs.remove(prepared.id)
            }
        }

        let orderedIDs = batchRecords.keys.sorted { lhs, rhs in
            (batchRecords[lhs]?.createdAt ?? .distantPast) <
                (batchRecords[rhs]?.createdAt ?? .distantPast)
        }
        var candidates: [Track] = []
        var seen = Set<String>()
        for id in orderedIDs {
            guard let record = batchRecords[id] else { continue }
            var window = 0
            for item in record.items where !item.isRunning {
                window += 1
                if window > DownloadRetryPolicy.prefetchWindowPerBatch { break }
                guard seen.insert(item.track.identityKey).inserted else { continue }
                candidates.append(item.track)
            }
        }

        for track in candidates {
            guard inFlightResolutionIDs.count < DownloadRetryPolicy.prefetchConcurrency else {
                break
            }
            let key = track.identityKey
            guard preparedResolutions[key] == nil else { continue }
            guard !isDownloaded(track), !isDownloading(track) else { continue }
            startPreparedResolution(for: track, quality: quality)
        }
    }

    private func startPreparedResolution(for track: Track, quality: AudioQuality) {
        let key = track.identityKey
        guard preparedResolutions[key] == nil else { return }
        let id = UUID()
        let task = Task<ResolvedPlayback, Error> { @MainActor [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.registry.resolveRemote(
                track: track,
                preferredQuality: quality
            )
        }
        preparedResolutions[key] = PreparedResolution(
            id: id,
            task: task,
            createdAt: Date(),
            quality: quality
        )
        inFlightResolutionIDs.insert(id)
        Task { @MainActor [weak self] in
            _ = await task.result
            guard let self else { return }
            self.inFlightResolutionIDs.remove(id)
            self.pumpPrefetch()
        }
    }

    /// Takes a prepared source URL for the transfer if one is still fresh.
    /// Returns nil when the caller must resolve the source itself.
    private func takePreparedResolution(
        for key: String,
        quality: AudioQuality
    ) async throws -> ResolvedPlayback? {
        guard let prepared = preparedResolutions.removeValue(forKey: key) else {
            return nil
        }
        guard prepared.quality == quality,
              Date().timeIntervalSince(prepared.createdAt)
                <= DownloadRetryPolicy.preparedResolutionTTL else {
            prepared.task.cancel()
            inFlightResolutionIDs.remove(prepared.id)
            return nil
        }
        defer { inFlightResolutionIDs.remove(prepared.id) }
        return try await prepared.task.value
    }

    private func cancelAllPreparedResolutions() {
        for prepared in preparedResolutions.values {
            prepared.task.cancel()
        }
        preparedResolutions.removeAll()
        inFlightResolutionIDs.removeAll()
    }

    // MARK: - Automatic retry

    /// Schedules a bounded automatic retry for a transient failure. Returns true
    /// when a retry is now pending. The failed record survives a relaunch via
    /// `retryAttempt`/`nextRetryAt`.
    @discardableResult
    private func scheduleAutomaticRetry(
        key: String,
        error: Error,
        asInterruption: Bool = false
    ) -> Bool {
        guard asInterruption || DownloadRetryPolicy.classification(of: error) == .transient else {
            return false
        }
        guard let index = transfers.firstIndex(where: { $0.id == key }),
              transfers[index].state == .failed,
              !activeIDs.contains(key) else {
            return false
        }
        let used = transfers[index].retryAttempt
        guard used < DownloadRetryPolicy.maxAutomaticRetries else { return false }
        let attempt = used + 1
        let delay = DownloadRetryPolicy.retryDelay(forAttempt: attempt)
        let seconds = Int(delay.rounded())
        let now = Date()
        transfers[index].retryAttempt = attempt
        transfers[index].nextRetryAt = now.addingTimeInterval(delay)
        transfers[index].message = asInterruption
            ? String(localized: "上次下载被中断，\(seconds) 秒后自动重试。")
            : String(localized: "\(error.localizedDescription)（\(seconds) 秒后自动重试）")
        transfers[index].updatedAt = now
        persistTransfers()
        startRetryTimer(for: key, generation: restoreGeneration)
        return true
    }

    private func startRetryTimer(for key: String, generation: Int) {
        cancelScheduledRetry(for: key)
        guard let nextRetryAt = transfers.first(where: { $0.id == key })?.nextRetryAt else {
            return
        }
        let delay = max(0, nextRetryAt.timeIntervalSinceNow)
        retryTasks[key] = Task { @MainActor [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled, let self, self.restoreGeneration == generation else {
                return
            }
            self.retryTasks[key] = nil
            self.performScheduledRetry(key: key)
        }
    }

    private func performScheduledRetry(key: String) {
        guard let index = transfers.firstIndex(where: { $0.id == key }),
              transfers[index].state == .failed,
              let nextRetryAt = transfers[index].nextRetryAt,
              !activeIDs.contains(key) else {
            return
        }
        if nextRetryAt > Date() {
            startRetryTimer(for: key, generation: restoreGeneration)
            return
        }
        let track = transfers[index].track
        guard !isDownloaded(track) else { return }
        transfers[index].nextRetryAt = nil
        transfers[index].updatedAt = Date()
        persistTransfers()
        Task { @MainActor [weak self] in
            do {
                try await self?.beginDownload(track, allowResumeData: true)
            } catch {
                // beginDownload records the outcome (hold, retry or failure).
            }
        }
    }

    private func cancelScheduledRetry(for key: String) {
        retryTasks[key]?.cancel()
        retryTasks[key] = nil
    }

    /// Stops an armed automatic retry and leaves the transfer as a manual
    /// failure, so a cancelled batch cannot keep downloading in the background.
    private func cancelAutomaticRetry(for key: String) {
        cancelScheduledRetry(for: key)
        guard let index = transfers.firstIndex(where: { $0.id == key }),
              transfers[index].state == .failed,
              transfers[index].nextRetryAt != nil else {
            return
        }
        transfers[index].nextRetryAt = nil
        transfers[index].message = String(localized: "下载失败，可手动重试。")
        transfers[index].updatedAt = Date()
        persistTransfers()
    }

    private func cancelAllScheduledRetries() {
        for task in retryTasks.values {
            task.cancel()
        }
        retryTasks.removeAll()
    }

    /// Arms one automatic retry for a download that was still marked
    /// `.downloading` when a previous process ended without a surviving
    /// background task. This is bounded by the same retry budget as network
    /// failures; a user pause/cancel is never treated this way.
    @discardableResult
    private func armRestoreRetry(for key: String) -> Bool {
        guard let index = transfers.firstIndex(where: { $0.id == key }),
              transfers[index].state == .failed,
              !activeIDs.contains(key) else {
            return false
        }
        let used = transfers[index].retryAttempt
        guard used < DownloadRetryPolicy.maxAutomaticRetries else { return false }
        let attempt = used + 1
        let delay = DownloadRetryPolicy.retryDelay(forAttempt: attempt)
        let now = Date()
        transfers[index].retryAttempt = attempt
        transfers[index].nextRetryAt = now.addingTimeInterval(delay)
        transfers[index].message = String(
            localized: "上次下载被中断，\(Int(delay.rounded())) 秒后自动重试。"
        )
        transfers[index].updatedAt = now
        return true
    }

    /// Records a failed attempt and either arms a bounded automatic retry or
    /// reports the permanent failure. Returns true when a retry was scheduled.
    @discardableResult
    private func recordFailure(
        key: String,
        track: Track,
        error: Error,
        resumeData: Data?,
        treatAsInterruption: Bool = false
    ) -> Bool {
        markFailed(key: key, error: error, resumeData: resumeData)
        guard let index = transfers.firstIndex(where: { $0.id == key }),
              transfers[index].state == .failed else {
            return false
        }
        let scheduled = scheduleAutomaticRetry(
            key: key,
            error: error,
            asInterruption: treatAsInterruption
        )
        if !scheduled {
            queueFailureNotification(for: track)
        }
        return scheduled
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
        cancelScheduledRetry(for: key)

        guard let task = tasks[key] else {
            // The source URL is still being resolved. Mark it paused so the
            // resolve result is discarded when it arrives.
            pausingIDs.remove(key)
            activeIDs.remove(key)
            transfers[index].state = .paused
            transfers[index].progress = nil
            transfers[index].holdReason = nil
            transfers[index].hasResumeData = resumeDataExists(for: key)
            transfers[index].nextRetryAt = nil
            transfers[index].message = transfers[index].hasResumeData
                ? nil
                : String(localized: "没有可用的续传数据，继续时会重新下载。")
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
        // A manual retry cancels any armed automatic retry and starts with a
        // fresh retry budget.
        cancelScheduledRetry(for: key)
        if transfers[index].state == .failed {
            transfers[index].retryAttempt = 0
            transfers[index].nextRetryAt = nil
            transfers[index].updatedAt = Date()
            persistTransfers()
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
        cancelScheduledRetry(for: key)
        activeIDs.remove(key)
        pausingIDs.remove(key)
        usedResumeData.remove(key)
        finalizingIDs.remove(key)
        queuedForWiFiIDs.remove(key)
        queuedForLowPowerIDs.remove(key)
        removeTransfer(key)
        removeResumeData(for: key)
        cancelBatchContainingRunningItem(key)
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
        let trimmedArtist = artist.lxTrimmed.isEmpty
            ? String(localized: "未知歌手")
            : artist.lxTrimmed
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
        DiskStore.remove(Self.batchRecordsFile)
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

        // A new attempt supersedes any armed automatic retry for this track.
        cancelScheduledRetry(for: key)
        if let holdReason = currentHoldReason {
            queueForHold(track, reason: holdReason)
            throw holdReason.downloadError
        }
        queuedForWiFiIDs.remove(key)
        queuedForLowPowerIDs.remove(key)
        if settings.settings.downloadNotificationsEnabled {
            DownloadNotificationPresenter.requestAuthorizationIfNeeded()
        }

        activeIDs.insert(key)
        if let index = transfers.firstIndex(where: { $0.id == key }) {
            transfers[index].state = .downloading
            transfers[index].progress = nil
            transfers[index].message = nil
            transfers[index].holdReason = nil
            transfers[index].hasResumeData = resumeDataExists(for: key)
            transfers[index].nextRetryAt = nil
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
            if let holdReason = (error as? DownloadError)?.holdReason {
                // The network or power state changed while the source URL was
                // being resolved. Keep the transfer queued so it resumes when
                // the blocking policy clears.
                queueForHold(track, reason: holdReason)
                throw error
            }
            activeIDs.remove(key)
            if error is CancellationError || Task.isCancelled {
                removeTransfer(key)
                persistTransfers()
                throw CancellationError()
            }
            recordFailure(key: key, track: track, error: error, resumeData: nil)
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

        let quality = settings.settings.preferredQuality
        let resolved: ResolvedPlayback
        if let prepared = try await takePreparedResolution(for: key, quality: quality) {
            resolved = prepared
        } else {
            resolved = try await registry.resolveRemote(track: track, preferredQuality: quality)
        }
        if Task.isCancelled { throw CancellationError() }
        if let holdReason = currentHoldReason { throw holdReason.downloadError }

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

    private var lowPowerBlocksTransfers: Bool {
        settings.settings.downloadsPauseInLowPowerMode
            && ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    /// The policy currently blocking new/renewed transfers, if any. Wi-Fi is
    /// checked first so a transfer on cellular with Wi-Fi-only enabled reports
    /// the network wait; once Wi-Fi is back the Low Power Mode hold takes over.
    private var currentHoldReason: TransferHoldReason? {
        if !canStartNetworkTransfer { return .wifi }
        if lowPowerBlocksTransfers { return .lowPower }
        return nil
    }

    /// Puts a transfer on hold until the blocking policy (Wi-Fi only or Low
    /// Power Mode) clears. The persisted record, hold reason and any resume data
    /// are kept so it can continue later.
    private func queueForHold(_ track: Track, reason: TransferHoldReason) {
        let key = track.identityKey
        cancelScheduledRetry(for: key)
        activeIDs.remove(key)
        queuedForWiFiIDs.remove(key)
        queuedForLowPowerIDs.remove(key)
        switch reason {
        case .wifi:
            queuedForWiFiIDs.insert(key)
        case .lowPower:
            queuedForLowPowerIDs.insert(key)
        }
        if let index = transfers.firstIndex(where: { $0.id == key }) {
            transfers[index].state = .paused
            transfers[index].progress = nil
            transfers[index].hasResumeData = resumeDataExists(for: key)
            transfers[index].message = reason.message
            transfers[index].holdReason = reason
            transfers[index].nextRetryAt = nil
            transfers[index].updatedAt = Date()
        } else {
            transfers.insert(
                DownloadTransfer(
                    track: track,
                    state: .paused,
                    progress: nil,
                    message: reason.message,
                    holdReason: reason
                ),
                at: 0
            )
        }
        // Any in-flight async caller (for example a batch download) should not
        // stay suspended while the transfer waits; the transfer itself stays
        // queued and resumes later.
        resolveWaiters(key, throwing: reason.downloadError)
        persistTransfers()
    }

    private func handleNetworkPath(wifiAvailable: Bool) {
        networkPathInitialized = true
        isWiFiPathAvailable = wifiAvailable
        resumeQueuedTransfersIfPossible()
        pumpPrefetch()
    }

    private func settingsDidChange() {
        // Turning Wi-Fi only / low-power pause off (or enabling background
        // downloads) may make queued transfers eligible to start again.
        resumeQueuedTransfersIfPossible()
        // Refresh pre-resolved URLs when background downloads or the preferred
        // quality changed; `pumpPrefetch` cancels stale preparations itself.
        pumpPrefetch()
    }

    private func lowPowerModeDidChange() {
        // Queued downloads resume automatically when Low Power Mode ends (or
        // when the user turns the pause setting off). Running transfers are not
        // cancelled retroactively; the policy only gates new/resumed starts.
        resumeQueuedTransfersIfPossible()
    }

    private func applicationDidEnterBackground() {
        // Flush completions still buffered for foreground coalescing before the
        // app can be suspended. Then fill the batch lookahead slot so the
        // background URLSession has pending work to continue.
        if !pendingNotificationTitles.isEmpty {
            flushCompletionNotifications()
        }
        if !pendingFailureTitles.isEmpty {
            flushFailureNotifications()
        }
        pumpPrefetch()
        pumpAllBatches()
    }

    private func applicationDidBecomeActive() {
        // Low Power Mode or Wi-Fi changes may not be delivered while the app is
        // suspended, so re-evaluate queued holds on activation. Also continue
        // any restored batch that is waiting to run now that the app is active.
        resumeQueuedTransfersIfPossible()
        pumpPrefetch()
        if didFinalizeRestoredTransfers {
            pumpAllBatches()
        }
    }

    private func synchronizeQueuedHolds(_ keys: Set<String>, to reason: TransferHoldReason) {
        var changed = false
        for key in keys {
            guard let index = transfers.firstIndex(where: { $0.id == key }),
                  transfers[index].state == .paused else {
                continue
            }
            if transfers[index].holdReason != reason {
                transfers[index].holdReason = reason
                transfers[index].message = reason.message
                changed = true
            }
            switch reason {
            case .wifi:
                if queuedForLowPowerIDs.remove(key) != nil { changed = true }
                if queuedForWiFiIDs.insert(key).inserted { changed = true }
            case .lowPower:
                if queuedForWiFiIDs.remove(key) != nil { changed = true }
                if queuedForLowPowerIDs.insert(key).inserted { changed = true }
            }
        }
        if changed {
            persistTransfers()
        }
    }

    private func resumeQueuedTransfersIfPossible() {
        // Rebuild set membership from the transfer records. A wake from
        // suspension can happen after a held key was removed for a start task
        // that never got to run; its persisted holdReason is authoritative.
        queuedForWiFiIDs = Set(transfers.filter {
            $0.state == .paused && $0.holdReason == .wifi
        }.map(\.id))
        queuedForLowPowerIDs = Set(transfers.filter {
            $0.state == .paused && $0.holdReason == .lowPower
        }.map(\.id))

        let heldKeys = queuedForWiFiIDs.union(queuedForLowPowerIDs)
        guard !heldKeys.isEmpty else { return }

        if let reason = currentHoldReason {
            // Keep the visible reason/message in sync when the blocking policy
            // changes (for example, Wi-Fi returned but Low Power Mode is on).
            synchronizeQueuedHolds(heldKeys, to: reason)
            return
        }

        let queuedKeys = heldKeys.sorted { lhs, rhs in
            let lhsDate = transfers.first(where: { $0.id == lhs })?.updatedAt ?? .distantPast
            let rhsDate = transfers.first(where: { $0.id == rhs })?.updatedAt ?? .distantPast
            return lhsDate < rhsDate
        }
        for key in queuedKeys {
            guard let transfer = transfers.first(where: { $0.id == key }) else {
                queuedForWiFiIDs.remove(key)
                queuedForLowPowerIDs.remove(key)
                continue
            }
            guard !isDownloaded(transfer.track) else {
                queuedForWiFiIDs.remove(key)
                queuedForLowPowerIDs.remove(key)
                continue
            }
            if transfer.state == .downloading || activeIDs.contains(key) ||
                transfer.state == .failed {
                // Already running again (or manually failed); do not resurrect.
                queuedForWiFiIDs.remove(key)
                queuedForLowPowerIDs.remove(key)
                continue
            }
            guard transfer.track.kind == .remote else {
                queuedForWiFiIDs.remove(key)
                queuedForLowPowerIDs.remove(key)
                continue
            }
            queuedForWiFiIDs.remove(key)
            queuedForLowPowerIDs.remove(key)
            Task { @MainActor [weak self] in
                guard let self else { return }
                // A second resume trigger (for example activation plus a power
                // notification) may have queued the same held item before this
                // task ran. Only the first task should start it.
                guard let current = self.transfers.first(where: { $0.id == key }),
                      current.state == .paused,
                      current.holdReason != nil else {
                    return
                }
                do {
                    try await self.beginDownload(current.track, allowResumeData: true)
                } catch {
                    // If a policy began blocking again, beginDownload re-queues
                    // the transfer. Other errors are recorded on the transfer.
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
        var interruptedKeys = Set<String>()
        for index in transfers.indices where transfers[index].state == .downloading {
            let key = transfers[index].id
            guard tasks[key] == nil else { continue }
            interruptedKeys.insert(key)
            activeIDs.remove(key)
            let hasData = resumeDataExists(for: key)
            transfers[index].state = .failed
            transfers[index].progress = nil
            transfers[index].holdReason = nil
            transfers[index].hasResumeData = hasData
            transfers[index].message = hasData
                ? String(localized: "上次下载被中断，点击重试可续传。")
                : String(localized: "上次下载被中断，点击重试会重新下载。")
            transfers[index].updatedAt = Date()
        }
        for key in interruptedKeys {
            armRestoreRetry(for: key)
        }
        persistTransfers()
        reconcileRestoredBatches()
        // Re-arm automatic retries whose persisted schedule was interrupted by
        // the relaunch, then refresh pre-resolved URLs for pending batch items.
        for transfer in transfers
        where transfer.state == .failed && transfer.nextRetryAt != nil {
            startRetryTimer(for: transfer.id, generation: restoreGeneration)
        }
        pumpPrefetch()
    }

    /// Reconciles persisted batch queues with the transfers/tasks that survived
    /// a relaunch, then starts pending items when policy allows. A paused or
    /// failed item left over from before the relaunch stays available in the
    /// downloads list but no longer blocks the remaining queue.
    private func reconcileRestoredBatches() {
        for id in Array(batchRecords.keys) {
            guard var record = batchRecords[id] else { continue }
            var changed = false
            var index = 0
            while index < record.items.count {
                let item = record.items[index]
                let key = item.track.identityKey
                if isDownloaded(item.track) {
                    record.items.remove(at: index)
                    applyBatchOutcome(.skippedDownloaded, to: id)
                    changed = true
                    continue
                }
                if item.isRunning {
                    if let transfer = transfers.first(where: { $0.id == key }) {
                        switch transfer.state {
                        case .downloading:
                            break
                        case .paused:
                            // User-paused or interrupted before relaunch: keep
                            // the transfer for manual resume, but let the rest
                            // of the queue continue.
                            record.items.remove(at: index)
                            changed = true
                            continue
                        case .failed:
                            record.items.remove(at: index)
                            applyBatchOutcome(
                                .failed("《\(item.track.title)》：\(transfer.message ?? "下载失败")"),
                                to: id
                            )
                            changed = true
                            continue
                        }
                    } else {
                        // The transfer/task did not survive; retry this item
                        // when the queue is pumped again.
                        record.items[index].isRunning = false
                        changed = true
                    }
                }
                index += 1
            }
            if record.items.isEmpty {
                batchRecords.removeValue(forKey: id)
                if let run = batchRuns[id] {
                    completeBatchRun(id: id, result: run.result)
                }
            } else if changed {
                batchRecords[id] = record
            }
        }
        persistBatches()
        pumpAllBatches()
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
                holdReason: transfer.holdReason,
                retryAttempt: transfer.retryAttempt,
                nextRetryAt: transfer.nextRetryAt,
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
            let state = record.state
            var message = record.message
            var holdReason = record.holdReason
            if state == .paused {
                if holdReason == nil, message == Self.waitingForWiFiMessage {
                    // Older builds only persisted the Wi-Fi wait message.
                    holdReason = .wifi
                }
                if holdReason == nil, message == Self.waitingForLowPowerMessage {
                    holdReason = .lowPower
                }
                if let holdReason {
                    message = holdReason.message
                }
                if !hasData, message == nil {
                    message = String(localized: "没有可用的续传数据，继续时会重新下载。")
                }
            } else {
                holdReason = nil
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
                    holdReason: holdReason,
                    hasResumeData: hasData,
                    updatedAt: record.updatedAt,
                    retryAttempt: record.retryAttempt ?? 0,
                    nextRetryAt: state == .failed ? record.nextRetryAt : nil
                )
            )
            if state == .downloading {
                // May still be running in the background session. It is
                // finalized once getAllTasks has been reconciled.
                activeIDs.insert(key)
            } else if state == .paused {
                // Preserve the hold queue across app launches so these
                // transfers continue automatically when the policy clears.
                switch holdReason {
                case .wifi:
                    queuedForWiFiIDs.insert(key)
                case .lowPower:
                    queuedForLowPowerIDs.insert(key)
                case nil:
                    break
                }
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

        guard let http = response as? HTTPURLResponse else {
            DiskStore.removeFile(at: stagedURL)
            finalizingIDs.remove(key)
            if usedResumeData.contains(key) {
                await retryWithoutResumeData(key: key)
            } else {
                let error = DownloadError.badResponse
                let willRetry = recordFailure(
                    key: key,
                    track: track,
                    error: error,
                    resumeData: nil
                )
                await batchTransferDidFail(key: key, error: error, willRetry: willRetry)
            }
            return
        }
        guard (200..<300).contains(http.statusCode) else {
            DiskStore.removeFile(at: stagedURL)
            finalizingIDs.remove(key)
            let error = DownloadHTTPStatusError(statusCode: http.statusCode)
            if usedResumeData.contains(key) {
                await retryWithoutResumeData(key: key)
            } else {
                let willRetry = recordFailure(
                    key: key,
                    track: track,
                    error: error,
                    resumeData: nil
                )
                await batchTransferDidFail(key: key, error: error, willRetry: willRetry)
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
                await retryWithoutResumeData(key: key)
            } else {
                let saveError = NSError(
                    domain: "RoyMMusic.Download",
                    code: 2,
                    userInfo: [
                        NSLocalizedDescriptionKey: String(
                            localized: "无法保存下载的音频文件。"
                        )
                    ]
                )
                let willRetry = recordFailure(
                    key: key,
                    track: track,
                    error: saveError,
                    resumeData: nil
                )
                await batchTransferDidFail(key: key, error: saveError, willRetry: willRetry)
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
        // Advance the persistent batch before returning so the background event
        // bridge does not release UIKit's completion handler until the next
        // batch item has a chance to enter the background session.
        await batchTransferDidComplete(key: key, track: track)
    }

    private func handleTaskFailure(
        taskIdentifier: Int,
        taskDescription: String?,
        error: Error,
        resumeData: Data?
    ) async {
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
            await retryWithoutResumeData(key: key)
            return
        }

        guard let track = transfers.first(where: { $0.id == key })?.track else {
            activeIDs.remove(key)
            return
        }
        // A system cancellation that still produced resume data (for example a
        // background task reclaimed by the system) is an interruption, not a
        // user cancellation. User pause/cancel paths are handled before this
        // point and never arm an automatic retry.
        let nsError = error as NSError
        let wasInterrupted = nsError.domain == NSURLErrorDomain
            && nsError.code == URLError.cancelled.rawValue
            && resumeData != nil
        activeIDs.remove(key)
        let willRetry = recordFailure(
            key: key,
            track: track,
            error: error,
            resumeData: resumeData,
            treatAsInterruption: wasInterrupted
        )
        await batchTransferDidFail(key: key, error: error, willRetry: willRetry)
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
            transfers[index].holdReason = nil
            transfers[index].hasResumeData = resumeDataExists(for: key)
            transfers[index].nextRetryAt = nil
            transfers[index].message = transfers[index].hasResumeData
                ? nil
                : String(localized: "暂停时未能保存续传数据，继续时会重新下载。")
            transfers[index].updatedAt = Date()
            persistTransfers()
        } else if resumeData != nil, transfers[index].state != .downloading {
            transfers[index].hasResumeData = resumeDataExists(for: key)
            transfers[index].message = nil
            transfers[index].holdReason = nil
            persistTransfers()
        }
    }

    /// Discards resume data and starts again with a fresh source resolution. The
    /// transfer stays in the active set so the user-visible state remains smooth.
    /// Awaiting this keeps the background completion handler held until the
    /// fresh task is enqueued (or the fallback is queued/failed).
    private func retryWithoutResumeData(key: String) async {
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
        transfers[index].holdReason = nil
        transfers[index].hasResumeData = false
        transfers[index].updatedAt = Date()
        persistTransfers()

        do {
            try await startFreshTask(for: track)
        } catch {
            if let holdReason = (error as? DownloadError)?.holdReason {
                queueForHold(track, reason: holdReason)
            } else {
                activeIDs.remove(key)
                if error is CancellationError || Task.isCancelled {
                    removeTransfer(key)
                    persistTransfers()
                    cancelBatchContainingRunningItem(key)
                } else {
                    let willRetry = recordFailure(
                        key: key,
                        track: track,
                        error: error,
                        resumeData: nil
                    )
                    await batchTransferDidFail(key: key, error: error, willRetry: willRetry)
                }
            }
        }
    }

    private func markFailed(key: String, error: Error, resumeData: Data?) {
        cancelScheduledRetry(for: key)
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
            transfers[index].holdReason = nil
            transfers[index].hasResumeData = resumeDataExists(for: key)
            transfers[index].nextRetryAt = nil
            transfers[index].updatedAt = Date()
            persistTransfers()
        }
        queuedForWiFiIDs.remove(key)
        queuedForLowPowerIDs.remove(key)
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

    /// Notifies only about failures that are final (permanent errors or an
    /// exhausted retry budget). Automatic retries themselves are silent, and
    /// failures close together are coalesced into one notification.
    private func queueFailureNotification(for track: Track) {
        guard settings.settings.downloadNotificationsEnabled else { return }
        if !pendingFailureTitles.contains(track.title) {
            pendingFailureTitles.append(track.title)
        }
        if UIApplication.shared.applicationState != .active {
            flushFailureNotifications()
            return
        }
        guard failureNotificationFlushTask == nil else { return }
        failureNotificationFlushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            self?.flushFailureNotifications()
        }
    }

    private func flushFailureNotifications() {
        failureNotificationFlushTask = nil
        let titles = pendingFailureTitles
        pendingFailureTitles.removeAll()
        guard !titles.isEmpty, settings.settings.downloadNotificationsEnabled else { return }
        DownloadNotificationPresenter.postFailed(titles: titles)
    }

    private func cancelPendingNotifications() {
        notificationFlushTask?.cancel()
        notificationFlushTask = nil
        pendingNotificationTitles.removeAll()
        failureNotificationFlushTask?.cancel()
        failureNotificationFlushTask = nil
        pendingFailureTitles.removeAll()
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
            transfers[index].holdReason = nil
            transfers[index].hasResumeData = resumeDataExists(for: key)
            transfers[index].nextRetryAt = nil
            transfers[index].message = transfers[index].hasResumeData
                ? nil
                : String(localized: "暂停时未能保存续传数据，继续时会重新下载。")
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
        cancelScheduledRetry(for: key)
        lastProgressPersist[key] = nil
        queuedForWiFiIDs.remove(key)
        queuedForLowPowerIDs.remove(key)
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
        queuedForLowPowerIDs.removeAll()
        ignoringTaskDescriptions.formUnion(cancelledTaskDescriptions)
        cancelAllBatches()
        cancelAllScheduledRetries()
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
    private static let failureIdentifier = "com.roym.music.downloads.failed"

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

    /// Posts one coalesced notification for final download failures. It uses a
    /// separate identifier from completions so the two never overwrite each
    /// other, and the fixed identifier replaces an older failure notice.
    static func postFailed(titles: [String]) {
        guard Bundle.main.bundleIdentifier != nil, !titles.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                deliverFailed(titles: titles, to: center)
            case .notDetermined:
                center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                    guard granted else { return }
                    deliverFailed(titles: titles, to: center)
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
        content.title = String(localized: "下载完成")
        if titles.count == 1, let title = titles.first {
            content.body = String(localized: "《\(title)》已下载完成，可离线收听。")
        } else {
            content.body = String(
                localized: "《\(titles.first ?? "")》等 \(titles.count) 首歌曲已下载完成。"
            )
        }
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: completionIdentifier,
            content: content,
            trigger: nil
        )
        center.add(request, withCompletionHandler: nil)
    }

    private static func deliverFailed(titles: [String], to center: UNUserNotificationCenter) {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "下载失败")
        if titles.count == 1, let title = titles.first {
            content.body = String(localized: "《\(title)》下载失败，可前往下载列表重试。")
        } else {
            content.body = String(
                localized: "《\(titles.first ?? "")》等 \(titles.count) 首歌曲下载失败，可前往下载列表重试。"
            )
        }
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: failureIdentifier,
            content: content,
            trigger: nil
        )
        center.add(request, withCompletionHandler: nil)
    }
}
