import Foundation

/// Bridges `URLSessionDownloadDelegate` callbacks to `DownloadManager`.
///
/// URLSession delivers callbacks on its own delegate queue, so this class only
/// stages completed files and forwards plain values. `DownloadManager` hops back
/// to the main actor and owns all state and persistence.
final class DownloadTransferDelegate: NSObject, URLSessionDownloadDelegate {
    var onProgress: ((_ taskIdentifier: Int, _ bytesWritten: Int64, _ totalWritten: Int64, _ expected: Int64) -> Void)?
    var onComplete: ((_ taskIdentifier: Int, _ stagedFileURL: URL, _ response: URLResponse?) -> Void)?
    var onFailure: ((_ taskIdentifier: Int, _ error: Error, _ resumeData: Data?) -> Void)?

    private let lock = NSLock()
    private var completedTaskIDs = Set<Int>()

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        onProgress?(downloadTask.taskIdentifier, bytesWritten, totalBytesWritten, totalBytesExpectedToWrite)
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
            lock.unlock()
            onFailure?(
                identifier,
                NSError(
                    domain: "RoyMMusic.Download",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "无法保存下载的临时文件。"]
                ),
                nil
            )
            return
        }

        lock.lock()
        completedTaskIDs.insert(identifier)
        lock.unlock()
        onComplete?(identifier, staged, downloadTask.response)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        let identifier = task.taskIdentifier
        lock.lock()
        let alreadyHandled = completedTaskIDs.remove(identifier) != nil
        lock.unlock()

        // Success was already delivered by didFinishDownloadingTo. Never report
        // a second outcome (or overwrite a finished item) from this callback.
        guard !alreadyHandled else { return }
        guard let error else {
            // Defensive: a task finished without delivering a file and without
            // an error. Report it so the manager can move the transfer to
            // "failed" instead of leaving it stuck at "downloading".
            onFailure?(
                identifier,
                NSError(
                    domain: "RoyMMusic.Download",
                    code: 3,
                    userInfo: [NSLocalizedDescriptionKey: "下载任务结束但没有收到音频文件。"]
                ),
                nil
            )
            return
        }

        let resumeData = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        onFailure?(identifier, error, resumeData)
    }
}
