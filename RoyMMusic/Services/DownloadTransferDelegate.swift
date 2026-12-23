import Foundation

/// Identifiers for the URL sessions used by the download manager.
enum DownloadSessionConfig {
    /// Must match the identifier used in `URLSessionConfiguration.background`.
    static let backgroundIdentifier = "com.roym.music.downloads"
}

/// Hands the UIKit background-session completion handler to the download
/// coordinator and calls it only after every URLSession event (and the
/// coordinator's follow-up work) has been processed.
///
/// UIKit may call `handleEventsForBackgroundURLSession` before or after the
/// URLSession delegate reports that the last event was delivered, so both
/// orderings are handled here.
final class BackgroundDownloadEventBridge {
    static let shared = BackgroundDownloadEventBridge()

    private let lock = NSLock()
    private var completionHandler: (() -> Void)?
    private var eventsFinishedBeforeHandler = false
    private var backgroundSessionClaimed = false

    private init() {}

    /// A process may only have one background URLSession per identifier.
    /// Claiming it prevents a second creation (which raises an Objective-C
    /// exception and crashes) and lets the caller fall back to the default
    /// session instead.
    func claimBackgroundSession() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if backgroundSessionClaimed { return false }
        backgroundSessionClaimed = true
        return true
    }

    func storeCompletionHandler(_ handler: @escaping () -> Void) {
        var handlerToCall: (() -> Void)?
        lock.lock()
        if eventsFinishedBeforeHandler {
            // Events finished while the app was in the background before UIKit
            // delivered the completion handler. Safe to call it now.
            eventsFinishedBeforeHandler = false
            handlerToCall = handler
        } else {
            completionHandler = handler
        }
        lock.unlock()
        if let handlerToCall {
            DispatchQueue.main.async(execute: handlerToCall)
        }
    }

    /// Called after all events for the background session have been delivered
    /// and the coordinator has finished processing them.
    ///
    /// When the app is in the foreground no completion handler is expected, so
    /// a stale "finished" marker is not kept around. When it is in the
    /// background, a handler that has not arrived yet is remembered and called
    /// as soon as UIKit delivers it.
    func eventsDidFinish(appInBackground: Bool) {
        var handlerToCall: (() -> Void)?
        lock.lock()
        if let handler = completionHandler {
            completionHandler = nil
            handlerToCall = handler
        } else if appInBackground {
            eventsFinishedBeforeHandler = true
        }
        lock.unlock()
        if let handlerToCall {
            DispatchQueue.main.async(execute: handlerToCall)
        }
    }
}

/// Bridges `URLSessionDownloadDelegate` callbacks to `DownloadManager`.
///
/// URLSession delivers callbacks on its own delegate queue, so this class only
/// stages completed files and forwards plain values. `DownloadManager` hops back
/// to the main actor and owns all state and persistence.
final class DownloadTransferDelegate: NSObject, URLSessionDownloadDelegate {
    var onProgress: ((_ taskIdentifier: Int, _ taskDescription: String?, _ bytesWritten: Int64, _ totalWritten: Int64, _ expected: Int64) -> Void)?
    var onComplete: ((_ taskIdentifier: Int, _ taskDescription: String?, _ stagedFileURL: URL, _ response: URLResponse?) -> Void)?
    var onFailure: ((_ taskIdentifier: Int, _ taskDescription: String?, _ error: Error, _ resumeData: Data?) -> Void)?
    /// Invoked once every background-session event has been delivered and the
    /// manager has finished handling the outcomes it reported.
    var onBackgroundEventsFinished: (() -> Void)?

    private let lock = NSLock()
    private var completedTaskIDs = Set<Int>()
    /// Number of outcomes handed to the manager that have not finished their
    /// asynchronous handling yet. Used to delay the background completion
    /// handler until files are moved and records are persisted.
    private var inFlightOutcomes = 0
    private var backgroundEventsPending = false

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        onProgress?(
            downloadTask.taskIdentifier,
            downloadTask.taskDescription,
            bytesWritten,
            totalBytesWritten,
            totalBytesExpectedToWrite
        )
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let identifier = downloadTask.taskIdentifier
        let staged: URL
        do {
            // URLSession deletes `location` when this callback returns, so the
            // file has to be moved to a stable place synchronously.
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("RoyMMusicDownloads", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            staged = directory.appendingPathComponent("\(UUID().uuidString).part")
            try? FileManager.default.removeItem(at: staged)
            try FileManager.default.moveItem(at: location, to: staged)
        } catch {
            lock.lock()
            completedTaskIDs.insert(identifier)
            inFlightOutcomes += 1
            lock.unlock()
            onFailure?(
                identifier,
                downloadTask.taskDescription,
                NSError(
                    domain: "RoyMMusic.Download",
                    code: 1,
                    userInfo: [
                        NSLocalizedDescriptionKey: String(
                            localized: "无法保存下载的临时文件。"
                        )
                    ]
                ),
                nil
            )
            return
        }

        lock.lock()
        completedTaskIDs.insert(identifier)
        inFlightOutcomes += 1
        lock.unlock()
        onComplete?(identifier, downloadTask.taskDescription, staged, downloadTask.response)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        let identifier = task.taskIdentifier
        let description = task.taskDescription
        lock.lock()
        let alreadyHandled = completedTaskIDs.remove(identifier) != nil
        lock.unlock()

        // Success was already delivered by didFinishDownloadingTo. Never report
        // a second outcome (or overwrite a finished item) from this callback.
        guard !alreadyHandled else { return }

        lock.lock()
        inFlightOutcomes += 1
        lock.unlock()

        guard let error else {
            // Defensive: a task finished without delivering a file and without
            // an error. Report it so the manager can move the transfer to
            // "failed" instead of leaving it stuck at "downloading".
            onFailure?(
                identifier,
                description,
                NSError(
                    domain: "RoyMMusic.Download",
                    code: 3,
                    userInfo: [
                        NSLocalizedDescriptionKey: String(
                            localized: "下载任务结束但没有收到音频文件。"
                        )
                    ]
                ),
                nil
            )
            return
        }

        let resumeData = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        onFailure?(identifier, description, error, resumeData)
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let shouldNotify: Bool
        lock.lock()
        if inFlightOutcomes == 0 {
            shouldNotify = true
        } else {
            backgroundEventsPending = true
            shouldNotify = false
        }
        lock.unlock()
        if shouldNotify {
            onBackgroundEventsFinished?()
        }
    }

    /// Called by the manager after it has done all asynchronous work for one
    /// reported outcome (file move, cover fetch, persistence, notification).
    func callbackProcessingFinished() {
        var shouldNotify = false
        lock.lock()
        if inFlightOutcomes > 0 {
            inFlightOutcomes -= 1
        }
        if inFlightOutcomes == 0, backgroundEventsPending {
            backgroundEventsPending = false
            shouldNotify = true
        }
        lock.unlock()
        if shouldNotify {
            onBackgroundEventsFinished?()
        }
    }
}
