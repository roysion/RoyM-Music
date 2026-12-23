import Foundation

struct PlaybackStreamValidation: Sendable {
    let isPlayable: Bool
    let statusCode: Int
    let contentType: String
    let detail: String

    var error: PlaybackStreamError {
        PlaybackStreamError.unavailable(detail: detail)
    }
}

enum PlaybackStreamError: LocalizedError, Sendable {
    case unavailable(detail: String)

    var errorDescription: String? {
        switch self {
        case .unavailable(let detail):
            return String(localized: "播放地址不可用：\(detail)")
        }
    }
}

/// A lightweight Range request in front of playback.
///
/// Some LX scripts return a URL successfully even when the endpoint behind it
/// is dead (for example an HTTP 522 from a proxy). Without this check the app
/// would stop at that URL and never try the next script or source candidate.
/// We only read a few kilobytes and cancel the task, so the cost is one small
/// request per candidate that the resolver is about to use.
final class PlaybackStreamValidator: @unchecked Sendable {
    static let shared = PlaybackStreamValidator()

    private init() {}

    func validate(url: URL, headers: [String: String]) async -> PlaybackStreamValidation {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 12
        request.setValue("bytes=0-4095", forHTTPHeaderField: "Range")
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        if request.value(forHTTPHeaderField: "User-Agent") == nil {
            request.setValue(
                "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15",
                forHTTPHeaderField: "User-Agent"
            )
        }

        do {
            let outcome = try await PlaybackRangeProbe(request: request, maxBytes: 4096).run()
            let contentType = outcome.contentType
            let lowerType = contentType.lowercased()
            let prefix = String(data: outcome.data.prefix(256), encoding: .utf8)?.lowercased() ?? ""

            var playable = (outcome.statusCode == 200 || outcome.statusCode == 206) && !outcome.data.isEmpty
            var detail: String
            if outcome.statusCode == 0 {
                detail = String(localized: "没有收到播放响应")
            } else if outcome.data.isEmpty {
                detail = String(localized: "HTTP \(outcome.statusCode) · 响应为空")
            } else {
                detail = "HTTP \(outcome.statusCode)"
            }
            if playable, lowerType.contains("text/html") {
                playable = false
                detail = String(localized: "HTTP \(outcome.statusCode) · 返回 HTML 页面")
            } else if playable, prefix.contains("<html") || prefix.contains("<!doctype html") {
                playable = false
                detail = String(localized: "HTTP \(outcome.statusCode) · 返回 HTML 页面")
            } else if playable, lowerType.contains("application/json") {
                playable = false
                detail = String(
                    localized: "HTTP \(outcome.statusCode) · 返回 JSON 而不是音频"
                )
            }

            if playable {
                detail = "HTTP \(outcome.statusCode) · \(outcome.data.count) bytes"
            }
            return PlaybackStreamValidation(
                isPlayable: playable,
                statusCode: outcome.statusCode,
                contentType: contentType,
                detail: detail
            )
        } catch {
            return PlaybackStreamValidation(
                isPlayable: false,
                statusCode: 0,
                contentType: "",
                detail: error.localizedDescription
            )
        }
    }
}

private struct PlaybackRangeOutcome {
    let statusCode: Int
    let contentType: String
    let data: Data
}

private final class PlaybackRangeProbe: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let request: URLRequest
    private let maxBytes: Int
    private var data = Data()
    private var response: HTTPURLResponse?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var continuation: CheckedContinuation<PlaybackRangeOutcome, Error>?

    init(request: URLRequest, maxBytes: Int) {
        self.request = request
        self.maxBytes = maxBytes
    }

    func run() async throws -> PlaybackRangeOutcome {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 20
            configuration.timeoutIntervalForResource = 30
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            let session = URLSession(
                configuration: configuration,
                delegate: self,
                delegateQueue: nil
            )
            self.session = session
            let task = session.dataTask(with: request)
            self.task = task
            task.resume()
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        self.response = response as? HTTPURLResponse
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let remaining = maxBytes - self.data.count
        if remaining > 0 {
            self.data.append(data.prefix(remaining))
        }
        if self.data.count >= maxBytes {
            task?.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let continuation else { return }
        self.continuation = nil
        if let error, (error as NSError).code != NSURLErrorCancelled {
            continuation.resume(throwing: error)
        } else {
            let outcome = PlaybackRangeOutcome(
                statusCode: response?.statusCode ?? 0,
                contentType: response?.value(forHTTPHeaderField: "Content-Type") ?? "",
                data: data
            )
            continuation.resume(returning: outcome)
        }
        session.invalidateAndCancel()
        self.session = nil
    }
}
