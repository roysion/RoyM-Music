import Foundation
import JavaScriptCore

struct LXScriptResolution: Sendable {
    let url: URL
    let headers: [String: String]
}

enum LXScriptRuntimeError: LocalizedError {
    case contextUnavailable
    case evaluationFailed(String)
    case initializationTimedOut
    case initializationFailed(String)
    case notInitialized
    case invocationTimedOut
    case invalidResult
    case handlerFailed(String)
    case requestFailed(String)
    case disposed

    var errorDescription: String? {
        switch self {
        case .contextUnavailable:
            return String(localized: "无法创建脚本运行环境")
        case .evaluationFailed(let message):
            return String(localized: "脚本执行失败：\(message)")
        case .initializationTimedOut:
            return String(localized: "脚本初始化超时")
        case .initializationFailed(let message):
            return message
        case .notInitialized:
            return String(localized: "脚本尚未初始化")
        case .invocationTimedOut:
            return String(localized: "脚本解析播放地址超时")
        case .invalidResult:
            return String(localized: "脚本没有返回可用的播放地址")
        case .handlerFailed(let message):
            return String(localized: "脚本处理请求失败：\(message)")
        case .requestFailed(let message):
            return message
        case .disposed:
            return String(localized: "脚本已停止")
        }
    }
}

/// One JavaScriptCore runtime for a single LX custom-source script.
final class LXScriptRuntime: @unchecked Sendable {
    private let record: LXScriptRecord
    private let queue: DispatchQueue
    private let session: URLSession
    private let bridge: LXScriptBridge
    private var virtualMachine: JSVirtualMachine?
    private var context: JSContext?

    private let stateLock = NSLock()
    private var disposed = false
    private var initState: LXInitState?
    private var pendingRequests: [Int: LXPendingRequest] = [:]
    private var requestTasks: [Int: URLSessionDataTask] = [:]
    private var timerTasks: [Int: Task<Void, Never>] = [:]
    private var nextRequestID = 0
    private var lastJavaScriptException: String?

    init(record: LXScriptRecord, session: URLSession? = nil) {
        self.record = record
        self.queue = DispatchQueue(label: "com.roym.lx.runtime.\(record.id.uuidString)")
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 15
            configuration.timeoutIntervalForResource = 60
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.httpCookieAcceptPolicy = .always
            configuration.httpShouldSetCookies = true
            self.session = URLSession(configuration: configuration)
        }
        self.bridge = LXScriptBridge()
        self.bridge.runtime = self
    }

    deinit {
        session.invalidateAndCancel()
    }

    func initialize(timeout: TimeInterval = 20) async throws -> [LXPlatform: LXDeclaredSource] {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                do {
                    continuation.resume(returning: try initializeSync(timeout: timeout))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func resolveMusicURL(
        platform: LXPlatform,
        musicInfoJSON: String,
        quality: AudioQuality,
        timeout: TimeInterval = 15
    ) async throws -> LXScriptResolution {
        let payloadJSON = try makeRequestPayload(
            platform: platform,
            musicInfoJSON: musicInfoJSON,
            quality: quality
        )
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                do {
                    let resultJSON = try resolveSync(payloadJSON: payloadJSON, timeout: timeout)
                    continuation.resume(returning: try extractResolution(from: resultJSON))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func dispose() {
        stateLock.lock()
        if disposed {
            stateLock.unlock()
            return
        }
        disposed = true
        let tasks = Array(requestTasks.values)
        requestTasks.removeAll()
        let timers = Array(timerTasks.values)
        timerTasks.removeAll()
        let pending = Array(pendingRequests.values)
        pendingRequests.removeAll()
        initState?.finish(.failure(LXScriptRuntimeError.disposed))
        stateLock.unlock()

        tasks.forEach { $0.cancel() }
        timers.forEach { $0.cancel() }
        pending.forEach { $0.finish(.failure(LXScriptRuntimeError.disposed)) }
        session.invalidateAndCancel()
    }

    // MARK: - Initialization

    private func initializeSync(timeout: TimeInterval) throws -> [LXPlatform: LXDeclaredSource] {
        let state = LXInitState()
        stateLock.lock()
        if disposed {
            stateLock.unlock()
            throw LXScriptRuntimeError.disposed
        }
        initState = state
        stateLock.unlock()

        let error = queue.sync { self.setupAndEvaluate() }
        if let error {
            dispose()
            throw LXScriptRuntimeError.evaluationFailed(error)
        }
        guard let result = state.wait(timeout: timeout) else {
            dispose()
            throw LXScriptRuntimeError.initializationTimedOut
        }
        switch result {
        case .success(let declarations):
            return declarations
        case .failure(let error):
            dispose()
            throw error
        }
    }

    private func setupAndEvaluate() -> String? {
        if context != nil {
            return String(localized: "脚本已经初始化")
        }
        let virtualMachine = JSVirtualMachine()
        guard let context = JSContext(virtualMachine: virtualMachine) else {
            return String(localized: "无法创建 JavaScript 运行环境")
        }
        self.virtualMachine = virtualMachine
        self.context = context
        context.exceptionHandler = { [weak self] _, exception in
            self?.recordException(exception)
        }
        context.setObject(bridge, forKeyedSubscript: "__lxNative" as NSString)
        context.setObject(record.metadata.name as NSString, forKeyedSubscript: "__lxMetaName" as NSString)
        context.setObject(
            record.metadata.description as NSString,
            forKeyedSubscript: "__lxMetaDescription" as NSString
        )
        context.setObject(
            record.metadata.version as NSString,
            forKeyedSubscript: "__lxMetaVersion" as NSString
        )
        context.setObject(
            record.metadata.author as NSString,
            forKeyedSubscript: "__lxMetaAuthor" as NSString
        )
        context.setObject(
            record.metadata.homepage as NSString,
            forKeyedSubscript: "__lxMetaHomepage" as NSString
        )
        context.setObject(record.rawScript as NSString, forKeyedSubscript: "__lxRawScript" as NSString)

        context.exception = nil
        _ = context.evaluateScript(LXJSPrelude.source)
        if let exception = context.exception {
            return exception.toString() ?? String(localized: "预加载脚本执行失败")
        }
        _ = context.evaluateScript(record.rawScript)
        if let exception = context.exception {
            return exception.toString() ?? String(localized: "脚本执行失败")
        }
        return nil
    }

    private func recordException(_ exception: JSValue?) {
        guard let exception else { return }
        let message = exception.toString() ?? String(localized: "未知 JavaScript 错误")
        stateLock.lock()
        lastJavaScriptException = message
        stateLock.unlock()
    }

    private func handleInited(payloadJSON: String) {
        let result = parseDeclaredSources(payloadJSON)
        stateLock.lock()
        let state = initState
        stateLock.unlock()
        state?.finish(result)
    }

    private func handleUpdateAlert(payloadJSON: String) {
        // The script notification is accepted so scripts that use it can finish
        // initializing. This version does not render a global update banner.
        _ = payloadJSON
    }

    private func parseDeclaredSources(
        _ payloadJSON: String
    ) -> Result<[LXPlatform: LXDeclaredSource], Error> {
        guard let data = payloadJSON.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              let payload = root as? [String: Any] else {
            return .failure(
                LXScriptRuntimeError.initializationFailed(String(localized: "脚本初始化事件的数据无效"))
            )
        }
        let sourceMap: [String: Any]
        if let sources = payload["sources"] as? [String: Any] {
            sourceMap = sources
        } else {
            sourceMap = payload
        }

        var declarations: [LXPlatform: LXDeclaredSource] = [:]
        for (key, rawValue) in sourceMap {
            guard let platform = Self.declarationPlatform(for: key),
                  let source = rawValue as? [String: Any] else { continue }
            if let type = source["type"] as? String, type != "music" { continue }
            let actions: [String]
            if let rawActions = source["actions"] as? [Any] {
                actions = rawActions.compactMap { $0 as? String }
            } else {
                actions = ["musicUrl"]
            }
            guard actions.contains("musicUrl") else { continue }
            let rawQualities = (source["qualitys"] as? [Any]) ?? []
            var qualities: [AudioQuality] = []
            for rawQuality in rawQualities {
                guard let value = rawQuality as? String,
                      let quality = AudioQuality(rawValue: value),
                      qualities.contains(quality) == false else { continue }
                qualities.append(quality)
            }
            guard !qualities.isEmpty else { continue }
            // Soda Music appears as both `qs` and `sd` (and sometimes the full
            // name) in real scripts. Keep the canonical declaration when both
            // shapes are present instead of letting dictionary order decide.
            if declarations[platform] != nil,
               key.lowercased() != platform.rawValue {
                continue
            }
            declarations[platform] = LXDeclaredSource(
                platform: platform,
                name: source["name"] as? String,
                actions: actions,
                qualities: qualities
            )
        }
        guard !declarations.isEmpty else {
            return .failure(
                LXScriptRuntimeError.initializationFailed(String(localized: "脚本没有声明受支持的在线平台"))
            )
        }
        return .success(declarations)
    }

    /// Maps the platform keys used by LX scripts onto the app's platform set.
    /// Soda Music is declared as `qs` by newer sources and as `sd` by older
    /// versions; `qishui` / `soda` are used by some third-party scripts. All of
    /// them fold onto `.qs` so a script declaring `qs` and `sd` does not create
    /// a duplicate platform. Unsupported keys such as `joox` still return nil
    /// and are ignored.
    private static func declarationPlatform(for key: String) -> LXPlatform? {
        switch key.lowercased() {
        case "sd", "qishui", "soda":
            return .qs
        default:
            return LXPlatform(rawValue: key)
        }
    }

    // MARK: - Handler invocation

    private func makeRequestPayload(
        platform: LXPlatform,
        musicInfoJSON: String,
        quality: AudioQuality
    ) throws -> String {
        guard let data = musicInfoJSON.data(using: .utf8),
              let musicInfo = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            throw LXScriptRuntimeError.invalidResult
        }
        let payload: [String: Any] = [
            "source": platform.rawValue,
            "action": "musicUrl",
            "info": [
                "type": quality.rawValue,
                "musicInfo": musicInfo
            ]
        ]
        guard let payloadData = try? JSONSerialization.data(withJSONObject: payload, options: []),
              let payloadJSON = String(data: payloadData, encoding: .utf8) else {
            throw LXScriptRuntimeError.invalidResult
        }
        return payloadJSON
    }

    private func resolveSync(payloadJSON: String, timeout: TimeInterval) throws -> String {
        let id = makeRequestID()
        let pending = LXPendingRequest()
        stateLock.lock()
        if disposed {
            stateLock.unlock()
            throw LXScriptRuntimeError.disposed
        }
        pendingRequests[id] = pending
        stateLock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            if self.isDisposedNow {
                self.finishPending(id, result: .failure(LXScriptRuntimeError.disposed))
                return
            }
            guard let context = self.context else {
                self.finishPending(id, result: .failure(LXScriptRuntimeError.notInitialized))
                return
            }
            guard let function = context.objectForKeyedSubscript("__lxInvokeRequest"),
                  !function.isUndefined else {
                self.finishPending(id, result: .failure(LXScriptRuntimeError.handlerFailed(String(localized: "脚本运行环境缺少请求处理入口"))))
                return
            }
            context.exception = nil
            _ = function.call(withArguments: [id, payloadJSON])
            if let exception = context.exception {
                self.finishPending(
                    id,
                    result: .failure(
                        LXScriptRuntimeError.handlerFailed(exception.toString() ?? String(localized: "未知 JavaScript 错误"))
                    )
                )
            }
        }

        guard let outcome = pending.wait(timeout: timeout) else {
            stateLock.lock()
            pendingRequests.removeValue(forKey: id)
            stateLock.unlock()
            throw LXScriptRuntimeError.invocationTimedOut
        }
        stateLock.lock()
        pendingRequests.removeValue(forKey: id)
        stateLock.unlock()
        switch outcome {
        case .success(let resultJSON):
            return resultJSON
        case .failure(let error):
            throw error
        }
    }

    private func makeRequestID() -> Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        nextRequestID += 1
        return nextRequestID
    }

    private func finishPending(_ id: Int, result: Result<String, Error>) {
        stateLock.lock()
        let pending = pendingRequests.removeValue(forKey: id)
        stateLock.unlock()
        pending?.finish(result)
    }

    private func extractResolution(from resultJSON: String) throws -> LXScriptResolution {
        guard let data = resultJSON.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            throw LXScriptRuntimeError.invalidResult
        }
        var headers: [String: String] = [:]
        guard let rawURL = Self.findURL(in: root, headers: &headers) else {
            throw LXScriptRuntimeError.invalidResult
        }
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw LXScriptRuntimeError.invalidResult
        }
        return LXScriptResolution(url: url, headers: headers)
    }

    private static func findURL(in value: Any, headers: inout [String: String]) -> String? {
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
                return trimmed
            }
            if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
                if let data = trimmed.data(using: .utf8),
                   let nested = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
                    return findURL(in: nested, headers: &headers)
                }
            }
            return nil
        }
        if let dictionary = value as? [String: Any] {
            if let rawHeaders = (dictionary["headers"] ?? dictionary["header"]) as? [String: Any] {
                var parsed: [String: String] = [:]
                for (key, headerValue) in rawHeaders {
                    if let string = headerValue as? String {
                        parsed[key] = string
                    } else if let number = headerValue as? NSNumber {
                        parsed[key] = number.stringValue
                    }
                }
                if !parsed.isEmpty {
                    headers = parsed
                }
            }
            let preferredKeys = [
                "url", "musicUrl", "playUrl", "src", "data", "result",
                "uri", "location", "link"
            ]
            for key in preferredKeys {
                if let value = dictionary[key], let url = findURL(in: value, headers: &headers) {
                    return url
                }
            }
            for (key, value) in dictionary where !preferredKeys.contains(key) {
                if key == "headers" || key == "header" { continue }
                if let url = findURL(in: value, headers: &headers) {
                    return url
                }
            }
            return nil
        }
        if let array = value as? [Any] {
            for item in array {
                if let url = findURL(in: item, headers: &headers) {
                    return url
                }
            }
        }
        return nil
    }

    // MARK: - Native bridge entry points (called on the runtime queue)

    fileprivate func handleInitedFromBridge(_ payloadJSON: String) {
        handleInited(payloadJSON: payloadJSON)
    }

    fileprivate func handleUpdateAlertFromBridge(_ payloadJSON: String) {
        handleUpdateAlert(payloadJSON: payloadJSON)
    }

    fileprivate func handleResolveRequestFromBridge(_ id: Int, _ resultJSON: String) {
        finishPending(id, result: .success(resultJSON))
    }

    fileprivate func handleRejectRequestFromBridge(_ id: Int, _ message: String) {
        finishPending(id, result: .failure(LXScriptRuntimeError.handlerFailed(message)))
    }

    fileprivate func handleStartRequestFromBridge(
        _ id: Int,
        _ urlString: String,
        _ optionsJSON: String
    ) {
        guard !isDisposedNow else { return }
        do {
            let request = try makeURLRequest(urlString: urlString, optionsJSON: optionsJSON)
            let options = try? parseOptions(optionsJSON)
            let rawResponse: Bool
            if let options, let responseType = options["responseType"] as? String {
                rawResponse = responseType == "text"
            } else {
                rawResponse = false
            }
            let task = session.dataTask(with: request) { [weak self] data, response, error in
                guard let self else { return }
                self.queue.async {
                    self.stateLock.lock()
                    self.requestTasks.removeValue(forKey: id)
                    self.stateLock.unlock()
                    self.finishRequest(
                        id: id,
                        data: data,
                        response: response,
                        error: error,
                        rawText: rawResponse
                    )
                }
            }
            stateLock.lock()
            requestTasks[id] = task
            stateLock.unlock()
            task.resume()
        } catch {
            deliverRequestFailure(id, error.localizedDescription)
        }
    }

    fileprivate func handleCancelRequestFromBridge(_ id: Int) {
        stateLock.lock()
        let task = requestTasks.removeValue(forKey: id)
        stateLock.unlock()
        task?.cancel()
    }

    fileprivate func handleScheduleTimerFromBridge(_ id: Int, _ delayMs: Double) {
        stateLock.lock()
        if disposed {
            stateLock.unlock()
            return
        }
        timerTasks[id]?.cancel()
        let wait = UInt64(max(0, min(delayMs, 3_600_000)) * 1_000_000)
        let task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: wait)
            guard !Task.isCancelled else { return }
            self?.queue.async { [weak self] in
                guard let self, !self.isDisposedNow else { return }
                self.stateLock.lock()
                let shouldRun = self.timerTasks[id] != nil
                if shouldRun { self.timerTasks[id] = nil }
                self.stateLock.unlock()
                guard shouldRun else { return }
                self.callJSFunction("__lxRunTimer", arguments: [id])
            }
        }
        timerTasks[id] = task
        stateLock.unlock()
    }

    fileprivate func handleCancelTimerFromBridge(_ id: Int) {
        stateLock.lock()
        let task = timerTasks.removeValue(forKey: id)
        stateLock.unlock()
        task?.cancel()
    }

    fileprivate func handleLogFromBridge(_ level: String, _ message: String) {
        _ = level
        _ = message
    }

    // MARK: - Networking

    private func parseOptions(_ optionsJSON: String) throws -> [String: Any] {
        guard let data = optionsJSON.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              let options = value as? [String: Any] else {
            throw LXScriptRuntimeError.requestFailed(String(localized: "请求参数格式无效"))
        }
        return options
    }

    private func makeURLRequest(urlString: String, optionsJSON: String) throws -> URLRequest {
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw LXScriptRuntimeError.requestFailed(String(localized: "无效的请求地址"))
        }
        let options = try parseOptions(optionsJSON)
        var request = URLRequest(url: url)
        let method = (options["method"] as? String)?.uppercased() ?? "GET"
        request.httpMethod = method
        request.timeoutInterval = timeoutInterval(options["timeout"])

        if let headers = options["headers"] as? [String: Any] {
            for (key, value) in headers {
                request.setValue(headerValue(value), forHTTPHeaderField: key)
            }
        }
        if request.value(forHTTPHeaderField: "User-Agent") == nil {
            request.setValue(
                "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
                forHTTPHeaderField: "User-Agent"
            )
        }

        let formObject = options["form"] ?? options["formData"]
        if let formString = formObject as? String {
            request.httpBody = Data(formString.utf8)
            if request.value(forHTTPHeaderField: "Content-Type") == nil {
                request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            }
        } else if let form = formObject as? [String: Any] {
            var pairs: [String] = []
            for (key, value) in form {
                pairs.append("\(formEncode(key))=\(formEncode(formValue(value)))")
            }
            request.httpBody = Data(pairs.joined(separator: "&").utf8)
            if request.value(forHTTPHeaderField: "Content-Type") == nil {
                request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            }
        } else if let body = options["body"] {
            if let string = body as? String {
                request.httpBody = Data(string.utf8)
            } else if JSONSerialization.isValidJSONObject(body) {
                request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])
                if request.value(forHTTPHeaderField: "Content-Type") == nil {
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                }
            }
        }
        return request
    }

    private func timeoutInterval(_ value: Any?) -> TimeInterval {
        guard let number = JSONTraversal.double(value), number > 0 else { return 15 }
        return min(max(number / 1000.0, 1), 60)
    }

    private func headerValue(_ value: Any) -> String {
        if let array = value as? [Any] {
            return array.map { String(describing: $0) }.joined(separator: ", ")
        }
        return String(describing: value)
    }

    private func formValue(_ value: Any) -> String {
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.stringValue }
        if JSONSerialization.isValidJSONObject(value),
           let data = try? JSONSerialization.data(withJSONObject: value, options: []),
           let string = String(data: data, encoding: .utf8) {
            return string
        }
        return String(describing: value)
    }

    private func formEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private func finishRequest(
        id: Int,
        data: Data?,
        response: URLResponse?,
        error: Error?,
        rawText: Bool
    ) {
        guard !isDisposedNow else { return }
        if let error {
            deliverRequestFailure(id, error.localizedDescription)
            return
        }
        guard let http = response as? HTTPURLResponse else {
            deliverRequestFailure(id, String(localized: "服务器没有返回有效响应"))
            return
        }
        let headers = httpHeaders(http)
        let body: Any
        if let data, !data.isEmpty {
            if rawText {
                body = String(decoding: data, as: UTF8.self)
            } else if let parsed = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
                body = parsed
            } else {
                body = String(decoding: data, as: UTF8.self)
            }
        } else {
            body = ""
        }
        let responseObject: [String: Any] = [
            "statusCode": http.statusCode,
            "statusMessage": HTTPURLResponse.localizedString(forStatusCode: http.statusCode),
            "headers": headers,
            "body": body
        ]
        guard let responseData = try? JSONSerialization.data(withJSONObject: responseObject, options: []),
              let responseJSON = String(data: responseData, encoding: .utf8) else {
            deliverRequestFailure(id, String(localized: "无法编码服务器响应"))
            return
        }
        callJSFunction("__lxDeliverResponse", arguments: [id, NSNull(), responseJSON])
    }

    private func deliverRequestFailure(_ id: Int, _ message: String) {
        guard !isDisposedNow else { return }
        callJSFunction("__lxDeliverResponse", arguments: [id, message, NSNull()])
    }

    private func httpHeaders(_ response: HTTPURLResponse) -> [String: String] {
        var headers: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            headers[String(describing: key)] = String(describing: value)
        }
        return headers
    }

    private func callJSFunction(_ name: String, arguments: [Any]) {
        guard !isDisposedNow, let context = context else { return }
        guard let function = context.objectForKeyedSubscript(name), !function.isUndefined else {
            return
        }
        context.exception = nil
        _ = function.call(withArguments: arguments)
        if let exception = context.exception {
            recordException(exception)
        }
    }

    private var isDisposedNow: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return disposed
    }
}

// MARK: - Async wait primitives

private final class LXInitState {
    let semaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var result: Result<[LXPlatform: LXDeclaredSource], Error>?

    func finish(_ result: Result<[LXPlatform: LXDeclaredSource], Error>) {
        lock.lock()
        guard self.result == nil else {
            lock.unlock()
            return
        }
        self.result = result
        lock.unlock()
        semaphore.signal()
    }

    func wait(timeout: TimeInterval) -> Result<[LXPlatform: LXDeclaredSource], Error>? {
        _ = semaphore.wait(timeout: .now() + timeout)
        lock.lock()
        defer { lock.unlock() }
        return result
    }
}

private final class LXPendingRequest {
    let semaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var result: Result<String, Error>?

    func finish(_ result: Result<String, Error>) {
        lock.lock()
        guard self.result == nil else {
            lock.unlock()
            return
        }
        self.result = result
        lock.unlock()
        semaphore.signal()
    }

    func wait(timeout: TimeInterval) -> Result<String, Error>? {
        _ = semaphore.wait(timeout: .now() + timeout)
        lock.lock()
        defer { lock.unlock() }
        return result
    }
}

// MARK: - JavaScript bridge

@objc protocol LXScriptBridgeExports: JSExport {
    func md5(_ value: String) -> String
    func aesEncrypt(_ dataBase64: String, _ mode: String, _ keyBase64: String, _ ivBase64: String) -> String
    func rsaEncrypt(_ dataBase64: String, _ key: String) -> String
    func randomBytes(_ size: Int) -> String
    func startRequest(_ id: Int, _ url: String, _ optionsJSON: String)
    func cancelRequest(_ id: Int)
    func receiveEvent(_ event: String, _ payloadJSON: String)
    func resolveRequest(_ id: Int, _ resultJSON: String)
    func rejectRequest(_ id: Int, _ message: String)
    func scheduleTimer(_ id: Int, _ delayMs: Double)
    func cancelTimer(_ id: Int)
    func log(_ level: String, _ message: String)
}

final class LXScriptBridge: NSObject, LXScriptBridgeExports {
    weak var runtime: LXScriptRuntime?

    func md5(_ value: String) -> String {
        LXCrypto.md5Hex(value)
    }

    func aesEncrypt(
        _ dataBase64: String,
        _ mode: String,
        _ keyBase64: String,
        _ ivBase64: String
    ) -> String {
        guard let data = LXCrypto.data(base64: dataBase64),
              let key = LXCrypto.data(base64: keyBase64) else {
            return ""
        }
        let iv = LXCrypto.data(base64: ivBase64) ?? Data()
        let isECB = mode.lowercased().contains("ecb")
        let normalizedKey = normalizeAESKey(key)
        let output: Data?
        if isECB {
            output = LXCrypto.aesEncrypt(data, key: normalizedKey, mode: .ecb, padding: false)
        } else {
            output = LXCrypto.aesEncrypt(
                data,
                key: normalizedKey,
                iv: normalizeAESIV(iv),
                mode: .cbc,
                padding: true
            )
        }
        return output?.base64EncodedString() ?? ""
    }

    func rsaEncrypt(_ dataBase64: String, _ key: String) -> String {
        guard let data = LXCrypto.data(base64: dataBase64),
              let output = LXCrypto.rsaEncryptNoPadding(input: data, publicKeyPEM: key) else {
            return ""
        }
        return output.base64EncodedString()
    }

    func randomBytes(_ size: Int) -> String {
        let count = max(0, min(size, 1_048_576))
        return LXCrypto.randomBytes(count).base64EncodedString()
    }

    func startRequest(_ id: Int, _ url: String, _ optionsJSON: String) {
        runtime?.handleStartRequestFromBridge(id, url, optionsJSON)
    }

    func cancelRequest(_ id: Int) {
        runtime?.handleCancelRequestFromBridge(id)
    }

    func receiveEvent(_ event: String, _ payloadJSON: String) {
        guard let runtime = runtime else { return }
        switch event {
        case "inited":
            runtime.handleInitedFromBridge(payloadJSON)
        case "updateAlert":
            runtime.handleUpdateAlertFromBridge(payloadJSON)
        default:
            break
        }
    }

    func resolveRequest(_ id: Int, _ resultJSON: String) {
        runtime?.handleResolveRequestFromBridge(id, resultJSON)
    }

    func rejectRequest(_ id: Int, _ message: String) {
        runtime?.handleRejectRequestFromBridge(id, message)
    }

    func scheduleTimer(_ id: Int, _ delayMs: Double) {
        runtime?.handleScheduleTimerFromBridge(id, delayMs)
    }

    func cancelTimer(_ id: Int) {
        runtime?.handleCancelTimerFromBridge(id)
    }

    func log(_ level: String, _ message: String) {
        runtime?.handleLogFromBridge(level, message)
    }

    private func normalizeAESKey(_ key: Data) -> Data {
        normalizeAESBlock(key)
    }

    private func normalizeAESIV(_ iv: Data) -> Data {
        normalizeAESBlock(iv)
    }

    private func normalizeAESBlock(_ data: Data) -> Data {
        if data.count == 16 { return data }
        if data.count > 16 { return Data(data.prefix(16)) }
        return data + Data(repeating: 0, count: 16 - data.count)
    }
}
