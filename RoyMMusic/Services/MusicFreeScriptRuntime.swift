import Foundation
import JavaScriptCore

// MARK: - Errors

enum MusicFreeRuntimeError: LocalizedError {
    case contextUnavailable
    case evaluationFailed(String)
    case initializationTimedOut
    case notInitialized
    case invocationTimedOut
    case invalidResult
    case handlerFailed(String)
    case requestFailed(String)
    case disposed

    var errorDescription: String? {
        switch self {
        case .contextUnavailable:
            return String(localized: "无法创建 MusicFree 脚本运行环境")
        case .evaluationFailed(let message):
            return String(localized: "MusicFree 插件加载失败：\(message)")
        case .initializationTimedOut:
            return String(localized: "MusicFree 插件加载超时")
        case .notInitialized:
            return String(localized: "MusicFree 插件尚未初始化")
        case .invocationTimedOut:
            return String(localized: "MusicFree 插件调用超时（网络过慢或插件没有返回结果）")
        case .invalidResult:
            return String(localized: "MusicFree 插件返回了无法识别的数据")
        case .handlerFailed(let message):
            return message.isEmpty ? String(localized: "MusicFree 插件执行失败") : message
        case .requestFailed(let message):
            return message
        case .disposed:
            return String(localized: "MusicFree 插件已卸载")
        }
    }
}

// MARK: - Async result box

/// Bridges a JavaScript-side completion callback to a Swift async result.
/// `attach` may happen before or after `resolve`; exactly one of them resumes
/// the continuation.
private final class MusicFreeAsyncResult<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    private var outcome: Result<Value, Error>?

    func attach(_ continuation: CheckedContinuation<Value, Error>) {
        lock.lock()
        if let outcome {
            lock.unlock()
            continuation.resume(with: outcome)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func resolve(_ result: Result<Value, Error>) {
        lock.lock()
        if outcome != nil {
            lock.unlock()
            return
        }
        outcome = result
        let continuation = continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(with: result)
    }
}

// MARK: - Runtime

/// One JavaScriptCore runtime for a single MusicFree plugin. JavaScript runs
/// on a private serial queue; network callbacks, timers and promise
/// continuations are pumped back onto that queue. All public methods are safe
/// to call from any task, and `dispose()` rejects pending work.
final class MusicFreeScriptRuntime: @unchecked Sendable {
    private let record: MusicFreeSourceRecord
    private let queue: DispatchQueue
    private let session: URLSession
    private let bridge: MusicFreeRuntimeBridge
    private let storageFileName: String

    private var virtualMachine: JSVirtualMachine?
    private var context: JSContext?

    private let stateLock = NSLock()
    private var disposed = false
    private var pendingInvocations: [Int: MusicFreeAsyncResult<String>] = [:]
    private var activeInitResult: MusicFreeAsyncResult<MusicFreePluginManifest>?
    private var httpTasks: [Int: URLSessionDataTask] = [:]
    private var timerTasks: [Int: Task<Void, Never>] = [:]
    private var nextInvocationID = 0
    private var storage: [String: String]
    private var recentLogs: [String] = []
    private var lastJavaScriptException: String?

    init(record: MusicFreeSourceRecord, session: URLSession? = nil) {
        self.record = record
        self.queue = DispatchQueue(label: "com.roym.musicfree.runtime.\(record.id.uuidString)")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = true
        configuration.httpCookieAcceptPolicy = .always
        configuration.waitsForConnectivity = false
        self.session = session ?? URLSession(configuration: configuration)
        self.bridge = MusicFreeRuntimeBridge()
        let storageName = "musicfree-storage-\(record.id.uuidString).json"
        self.storageFileName = storageName
        self.storage = DiskStore.load([String: String].self, from: storageName) ?? [:]
        self.bridge.runtime = self
    }

    deinit {
        session.invalidateAndCancel()
    }

    // MARK: - Loading a plugin

    func initialize(timeout: TimeInterval = 20) async throws -> MusicFreePluginManifest {
        if Task.isCancelled { throw CancellationError() }
        let result = MusicFreeAsyncResult<MusicFreePluginManifest>()
        stateLock.lock()
        if disposed {
            stateLock.unlock()
            throw MusicFreeRuntimeError.disposed
        }
        activeInitResult = result
        stateLock.unlock()

        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + max(0.1, timeout)) { [weak self] in
            self?.finishInitialization(result, outcome: .failure(MusicFreeRuntimeError.initializationTimedOut))
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<MusicFreePluginManifest, Error>) in
                result.attach(continuation)
                if Task.isCancelled {
                    self.finishInitialization(result, outcome: .failure(CancellationError()))
                    return
                }
                queue.async { [weak self] in
                    guard let self else {
                        result.resolve(.failure(MusicFreeRuntimeError.disposed))
                        return
                    }
                    self.setupAndLoad(result)
                }
            }
        } onCancel: { [weak self] in
            self?.finishInitialization(result, outcome: .failure(CancellationError()))
        }
    }

    private func finishInitialization(
        _ result: MusicFreeAsyncResult<MusicFreePluginManifest>,
        outcome: Result<MusicFreePluginManifest, Error>
    ) {
        stateLock.lock()
        if activeInitResult === result {
            activeInitResult = nil
        }
        stateLock.unlock()
        result.resolve(outcome)
    }

    private func setupAndLoad(_ result: MusicFreeAsyncResult<MusicFreePluginManifest>) {
        guard !isDisposedNow else {
            result.resolve(.failure(MusicFreeRuntimeError.disposed))
            return
        }
        if let error = setupContext() {
            result.resolve(.failure(MusicFreeRuntimeError.evaluationFailed(error)))
            return
        }
        guard let context,
              let load = context.objectForKeyedSubscript("__mfLoadPlugin"),
              !load.isUndefined else {
            result.resolve(
                .failure(
                    MusicFreeRuntimeError.evaluationFailed(
                        String(localized: "运行环境缺少插件加载入口")
                    )
                )
            )
            return
        }

        context.exception = nil
        let returnValue = load.call(withArguments: [record.rawScript])
        if let exception = context.exception {
            result.resolve(
                .failure(
                    MusicFreeRuntimeError.evaluationFailed(
                        exception.toString() ?? String(localized: "未知 JavaScript 错误")
                    )
                )
            )
            return
        }
        guard let json = returnValue?.toString(),
              let data = json.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              let dictionary = value as? [String: Any] else {
            result.resolve(.failure(MusicFreeRuntimeError.invalidResult))
            return
        }
        if let message = dictionary["error"] as? String {
            result.resolve(.failure(MusicFreeRuntimeError.evaluationFailed(message)))
            return
        }
        do {
            let manifest = try Self.manifest(from: dictionary)
            result.resolve(.success(manifest))
        } catch {
            result.resolve(.failure(error))
        }
    }

    private func setupContext() -> String? {
        if context != nil {
            return String(localized: "插件已经初始化")
        }
        let virtualMachine = JSVirtualMachine()
        guard let context = JSContext(virtualMachine: virtualMachine) else {
            return String(localized: "无法创建 JavaScript 运行环境")
        }
        self.virtualMachine = virtualMachine
        self.context = context
        context.exceptionHandler = { [weak self] _, exception in
            guard let exception else { return }
            self?.recordException(exception)
        }
        context.setObject(bridge, forKeyedSubscript: "__mfNative" as NSString)
        context.setObject(Self.appVersion as NSString, forKeyedSubscript: "__mfAppVersion" as NSString)
        context.setObject(Self.language as NSString, forKeyedSubscript: "__mfLang" as NSString)
        if let variablesJSON = Self.userVariablesJSON(record.userVariables) {
            // Pass the user's values as data rather than interpolating them
            // into source, so large cookies/tokens cannot break evaluation.
            // The prelude reads this object when it creates env.userVariables.
            context.setObject(
                variablesJSON as NSString,
                forKeyedSubscript: "__mfUserVariablesJSON" as NSString
            )
            context.exception = nil
            _ = context.evaluateScript(
                "globalThis.__mfUserVariables = JSON.parse(globalThis.__mfUserVariablesJSON);"
            )
            if let exception = context.exception {
                let message = exception.toString()
                    ?? String(localized: "MusicFree 用户变量注入失败")
                self.context = nil
                self.virtualMachine = nil
                return message
            }
        }
        context.exception = nil
        _ = context.evaluateScript(MusicFreeJSPrelude.source)
        if let exception = context.exception {
            let message = exception.toString() ?? String(localized: "MusicFree 预置运行环境执行失败")
            self.context = nil
            self.virtualMachine = nil
            return message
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

    private static let appVersion: String = {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0.0"
    }()

    private static let language: String = {
        Locale.preferredLanguages.first ?? "zh_CN"
    }()

    private static func manifest(from dictionary: [String: Any]) throws -> MusicFreePluginManifest {
        let platform = (dictionary["platform"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !platform.isEmpty else {
            throw MusicFreeImportError.missingPlatform
        }
        if platform == "本地" {
            throw MusicFreeImportError.reservedPlatform(platform)
        }
        let parsedVariables = parseUserVariables(dictionary["userVariables"])
        let declaredKeys = stringArray(dictionary["userVariableKeys"])
        let effectiveVariables = parsedVariables.isEmpty
            ? declaredKeys.map { MusicFreeUserVariable(key: $0) }
            : parsedVariables
        let userVariableKeys = declaredKeys.isEmpty
            ? effectiveVariables.map(\.key)
            : declaredKeys
        let manifest = MusicFreePluginManifest(
            platform: platform,
            name: string(dictionary["name"]),
            version: string(dictionary["version"]).isEmpty ? "0.0.0" : string(dictionary["version"]),
            author: string(dictionary["author"]),
            description: string(dictionary["description"]),
            homepage: string(dictionary["homepage"]),
            srcURL: nonEmptyString(dictionary["srcUrl"]),
            supportedSearchTypes: stringArray(dictionary["supportedSearchType"]),
            qualitys: stringArray(dictionary["qualitys"]),
            methodNames: stringArray(dictionary["methods"]),
            userVariableKeys: userVariableKeys,
            userVariables: effectiveVariables
        )
        guard !manifest.methodNames.isEmpty else {
            throw MusicFreeImportError.noPluginMethods
        }
        return manifest
    }

    private static func string(_ value: Any?) -> String {
        (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        let text = string(value)
        return text.isEmpty ? nil : text
    }

    private static func stringArray(_ value: Any?) -> [String] {
        guard let array = value as? [Any] else { return [] }
        return array.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func parseUserVariables(_ value: Any?) -> [MusicFreeUserVariable] {
        guard let array = value as? [Any] else { return [] }
        var result: [MusicFreeUserVariable] = []
        var seen: Set<String> = []
        for raw in array {
            let descriptor: MusicFreeUserVariable?
            if let key = raw as? String {
                let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
                descriptor = trimmed.isEmpty ? nil : MusicFreeUserVariable(key: trimmed)
            } else if let dictionary = raw as? [String: Any] {
                let key = string(dictionary["key"])
                guard !key.isEmpty else { continue }
                descriptor = MusicFreeUserVariable(
                    key: key,
                    name: nonEmptyString(dictionary["name"]),
                    hint: nonEmptyString(dictionary["hint"]),
                    type: nonEmptyString(dictionary["type"]),
                    secure: bool(dictionary["secure"]),
                    defaultValue: scalarString(dictionary["defaultValue"])
                )
            } else {
                descriptor = nil
            }
            guard let descriptor, seen.insert(descriptor.key).inserted else { continue }
            result.append(descriptor)
        }
        return result
    }

    private static func bool(_ value: Any?) -> Bool? {
        if let flag = value as? Bool { return flag }
        if let number = value as? NSNumber { return number.boolValue }
        if let text = value as? String {
            switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1", "yes":
                return true
            case "false", "0", "no":
                return false
            default:
                return nil
            }
        }
        return nil
    }

    private static func scalarString(_ value: Any?) -> String? {
        if let text = value as? String {
            return text.isEmpty ? nil : text
        }
        if let number = value as? NSNumber {
            return number.stringValue
        }
        return nil
    }

    private static func userVariablesJSON(_ values: [String: String]) -> String? {
        let data = (try? JSONSerialization.data(withJSONObject: values, options: []))
            ?? Data("{}".utf8)
        return String(data: data, encoding: .utf8)
    }

    // MARK: - Invoking plugin methods

    /// Invokes one exported plugin method. The method name and argument array
    /// are supplied by `MusicFreeSourceManager`; the returned value is the
    /// JSON string produced by the plugin.
    func invoke(method: String, argumentsJSON: String, timeout: TimeInterval = 20) async throws -> String {
        if Task.isCancelled { throw CancellationError() }
        let id = makeInvocationID()
        let result = MusicFreeAsyncResult<String>()
        stateLock.lock()
        if disposed {
            stateLock.unlock()
            throw MusicFreeRuntimeError.disposed
        }
        pendingInvocations[id] = result
        stateLock.unlock()

        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + max(0.1, timeout)) { [weak self] in
            self?.finishInvocation(id, outcome: .failure(MusicFreeRuntimeError.invocationTimedOut))
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
                result.attach(continuation)
                if Task.isCancelled {
                    self.finishInvocation(id, outcome: .failure(CancellationError()))
                    return
                }
                queue.async { [weak self] in
                    guard let self else {
                        result.resolve(.failure(MusicFreeRuntimeError.disposed))
                        return
                    }
                    self.performInvoke(
                        id: id,
                        method: method,
                        argumentsJSON: argumentsJSON,
                        result: result
                    )
                }
            }
        } onCancel: { [weak self] in
            self?.finishInvocation(id, outcome: .failure(CancellationError()))
        }
    }

    private func performInvoke(
        id: Int,
        method: String,
        argumentsJSON: String,
        result: MusicFreeAsyncResult<String>
    ) {
        guard !isDisposedNow else {
            result.resolve(.failure(MusicFreeRuntimeError.disposed))
            return
        }
        guard let context,
              let function = context.objectForKeyedSubscript("__mfInvoke"),
              !function.isUndefined else {
            result.resolve(.failure(MusicFreeRuntimeError.notInitialized))
            return
        }
        context.exception = nil
        _ = function.call(withArguments: [id, method, argumentsJSON])
        if let exception = context.exception {
            result.resolve(
                .failure(
                    MusicFreeRuntimeError.handlerFailed(
                        exception.toString() ?? String(localized: "未知 JavaScript 错误")
                    )
                )
            )
        }
    }

    private func makeInvocationID() -> Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        nextInvocationID += 1
        return nextInvocationID
    }

    private func finishInvocation(_ id: Int, outcome: Result<String, Error>) {
        stateLock.lock()
        let pending = pendingInvocations.removeValue(forKey: id)
        stateLock.unlock()
        pending?.resolve(outcome)
    }

    fileprivate func handleResolveInvocation(_ id: Int, _ resultJSON: String) {
        finishInvocation(id, outcome: .success(resultJSON))
    }

    fileprivate func handleRejectInvocation(_ id: Int, _ message: String) {
        finishInvocation(id, outcome: .failure(MusicFreeRuntimeError.handlerFailed(message)))
    }

    // MARK: - Disposal

    func dispose() {
        stateLock.lock()
        if disposed {
            stateLock.unlock()
            return
        }
        disposed = true
        let tasks = Array(httpTasks.values)
        httpTasks.removeAll()
        let timers = Array(timerTasks.values)
        timerTasks.removeAll()
        let pending = Array(pendingInvocations.values)
        pendingInvocations.removeAll()
        let initResult = activeInitResult
        activeInitResult = nil
        stateLock.unlock()

        tasks.forEach { $0.cancel() }
        timers.forEach { $0.cancel() }
        pending.forEach { $0.resolve(.failure(MusicFreeRuntimeError.disposed)) }
        initResult?.resolve(.failure(MusicFreeRuntimeError.disposed))
        session.invalidateAndCancel()

        queue.async { [weak self] in
            self?.context = nil
            self?.virtualMachine = nil
        }
    }

    private var isDisposedNow: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return disposed
    }

    // MARK: - JavaScript helpers (always called on `queue`)

    private func callJSFunction(_ name: String, arguments: [Any]) {
        guard !isDisposedNow, let context else { return }
        guard let function = context.objectForKeyedSubscript(name), !function.isUndefined else { return }
        context.exception = nil
        _ = function.call(withArguments: arguments)
        if let exception = context.exception {
            recordException(exception)
        }
    }

    // MARK: - HTTP bridge

    fileprivate func handleHTTPRequest(_ id: Int, _ urlString: String, _ optionsJSON: String) {
        guard !isDisposedNow else { return }
        do {
            let prepared = try makeRequest(urlString: urlString, optionsJSON: optionsJSON)
            let task = session.dataTask(with: prepared.request) { [weak self] data, response, error in
                guard let self else { return }
                self.queue.async {
                    self.stateLock.lock()
                    self.httpTasks.removeValue(forKey: id)
                    self.stateLock.unlock()
                    self.finishHTTP(
                        id: id,
                        data: data,
                        response: response,
                        error: error,
                        responseType: prepared.responseType
                    )
                }
            }
            stateLock.lock()
            if disposed {
                stateLock.unlock()
                task.cancel()
                return
            }
            httpTasks[id] = task
            stateLock.unlock()
            task.resume()
        } catch {
            let message = error.localizedDescription
            queue.async { [weak self] in
                self?.deliverHTTPFailure(id: id, message: message)
            }
        }
    }

    fileprivate func handleCancelHTTPRequest(_ id: Int) {
        stateLock.lock()
        let task = httpTasks.removeValue(forKey: id)
        stateLock.unlock()
        task?.cancel()
    }

    private func makeRequest(
        urlString: String,
        optionsJSON: String
    ) throws -> (request: URLRequest, responseType: String) {
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            throw MusicFreeRuntimeError.requestFailed(String(localized: "无效的请求地址"))
        }
        guard let data = optionsJSON.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              let options = value as? [String: Any] else {
            throw MusicFreeRuntimeError.requestFailed(String(localized: "请求参数格式无效"))
        }

        var request = URLRequest(url: url)
        let method = (options["method"] as? String)?.uppercased() ?? "GET"
        request.httpMethod = method

        if let headers = options["headers"] as? [String: Any] {
            for (key, rawValue) in headers {
                guard !key.isEmpty else { continue }
                request.setValue(headerValue(rawValue), forHTTPHeaderField: key)
            }
        }
        if request.value(forHTTPHeaderField: "User-Agent") == nil {
            request.setValue("MusicFree/1.0.0", forHTTPHeaderField: "User-Agent")
        }

        if let base64 = options["bodyBase64"] as? String, !base64.isEmpty {
            request.httpBody = Data(base64Encoded: base64, options: [.ignoreUnknownCharacters])
        } else if let body = options["body"] as? String {
            request.httpBody = Data(body.utf8)
        }

        let timeoutMs = JSONTraversal.double(options["timeoutMs"]) ?? 20_000
        if timeoutMs <= 0 {
            request.timeoutInterval = 120
        } else {
            request.timeoutInterval = min(max(timeoutMs / 1000.0, 1), 120)
        }

        let rawResponseType = (options["responseType"] as? String)?.lowercased() ?? "json"
        let responseType: String
        switch rawResponseType {
        case "arraybuffer": responseType = "arraybuffer"
        case "text": responseType = "text"
        default: responseType = "json"
        }
        return (request, responseType)
    }

    private func headerValue(_ value: Any) -> String {
        if let array = value as? [Any] {
            return array.map { String(describing: $0) }.joined(separator: ", ")
        }
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.stringValue }
        return String(describing: value)
    }

    private func finishHTTP(
        id: Int,
        data: Data?,
        response: URLResponse?,
        error: Error?,
        responseType: String
    ) {
        guard !isDisposedNow else { return }
        if let error {
            deliverHTTPFailure(id: id, message: error.localizedDescription)
            return
        }
        guard let http = response as? HTTPURLResponse else {
            deliverHTTPFailure(id: id, message: String(localized: "服务器没有返回有效响应"))
            return
        }

        var payload: [String: Any] = [
            "status": http.statusCode,
            "statusText": HTTPURLResponse.localizedString(forStatusCode: http.statusCode),
            "headers": headersDictionary(http),
            "responseURL": http.url?.absoluteString ?? ""
        ]
        let body = data ?? Data()
        switch responseType {
        case "arraybuffer":
            payload["dataBase64"] = body.base64EncodedString()
        case "text":
            payload["data"] = String(decoding: body, as: UTF8.self)
        default:
            if body.isEmpty {
                payload["data"] = ""
            } else if let parsed = try? JSONSerialization.jsonObject(with: body, options: [.fragmentsAllowed]) {
                payload["data"] = parsed
            } else {
                payload["data"] = String(decoding: body, as: UTF8.self)
            }
        }

        guard let responseData = try? JSONSerialization.data(withJSONObject: payload, options: []),
              let responseJSON = String(data: responseData, encoding: .utf8) else {
            deliverHTTPFailure(id: id, message: String(localized: "无法编码服务器响应"))
            return
        }
        callJSFunction("__mfHttpResponse", arguments: [id, NSNull(), responseJSON])
    }

    private func deliverHTTPFailure(id: Int, message: String) {
        guard !isDisposedNow else { return }
        callJSFunction("__mfHttpResponse", arguments: [id, message, NSNull()])
    }

    private func headersDictionary(_ response: HTTPURLResponse) -> [String: String] {
        var headers: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            headers[String(describing: key).lowercased()] = String(describing: value)
        }
        return headers
    }

    // MARK: - Timer bridge

    fileprivate func handleScheduleTimer(_ id: Int, _ delayMs: Double) {
        guard !isDisposedNow else { return }
        let nanoseconds = UInt64(max(0, min(delayMs, 3_600_000)) * 1_000_000)
        let task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            self?.queue.async { [weak self] in
                guard let self, !self.isDisposedNow else { return }
                self.stateLock.lock()
                let shouldFire = self.timerTasks[id] != nil
                if shouldFire { self.timerTasks[id] = nil }
                self.stateLock.unlock()
                if shouldFire {
                    self.callJSFunction("__mfTimerFired", arguments: [id])
                }
            }
        }
        stateLock.lock()
        if disposed {
            stateLock.unlock()
            task.cancel()
            return
        }
        timerTasks[id]?.cancel()
        timerTasks[id] = task
        stateLock.unlock()
    }

    fileprivate func handleCancelTimer(_ id: Int) {
        stateLock.lock()
        let task = timerTasks.removeValue(forKey: id)
        stateLock.unlock()
        task?.cancel()
    }

    // MARK: - Log, storage and crypto bridge

    fileprivate func handleLog(_ level: String, _ message: String) {
        let line = "\(level): \(String(message.prefix(1_000)))"
        stateLock.lock()
        recentLogs.append(line)
        if recentLogs.count > 40 {
            recentLogs.removeFirst(recentLogs.count - 40)
        }
        stateLock.unlock()
    }

    fileprivate func handleStorageGet(_ key: String) -> String? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return storage[key]
    }

    fileprivate func handleStorageSet(_ key: String, _ value: String) {
        stateLock.lock()
        storage[key] = value
        let snapshot = storage
        stateLock.unlock()
        DiskStore.save(snapshot, to: storageFileName)
    }

    fileprivate func handleStorageRemove(_ key: String) {
        stateLock.lock()
        storage.removeValue(forKey: key)
        let snapshot = storage
        stateLock.unlock()
        DiskStore.save(snapshot, to: storageFileName)
    }

    fileprivate func handleStorageClear() {
        stateLock.lock()
        storage.removeAll()
        stateLock.unlock()
        DiskStore.remove(storageFileName)
    }

    fileprivate func handleHash(_ algorithm: String, _ dataBase64: String) -> String {
        guard let data = Data(base64Encoded: dataBase64, options: [.ignoreUnknownCharacters]) else {
            return ""
        }
        return MusicFreeCrypto.hashHex(algorithm: algorithm, data: data)
    }

    fileprivate func handleHmac(_ algorithm: String, _ keyBase64: String, _ dataBase64: String) -> String {
        guard let key = Data(base64Encoded: keyBase64, options: [.ignoreUnknownCharacters]),
              let data = Data(base64Encoded: dataBase64, options: [.ignoreUnknownCharacters]) else {
            return ""
        }
        return MusicFreeCrypto.hmacHex(algorithm: algorithm, key: key, data: data)
    }

    fileprivate func handleAESEncrypt(
        _ dataBase64: String,
        _ keyBase64: String,
        _ ivBase64: String,
        _ mode: String,
        _ padding: Bool
    ) -> String? {
        guard let data = Data(base64Encoded: dataBase64, options: [.ignoreUnknownCharacters]),
              let key = Data(base64Encoded: keyBase64, options: [.ignoreUnknownCharacters]) else {
            return nil
        }
        let iv = Data(base64Encoded: ivBase64, options: [.ignoreUnknownCharacters]) ?? Data()
        guard let output = MusicFreeCrypto.aesEncrypt(
            data: data,
            key: key,
            iv: iv,
            mode: mode,
            padding: padding
        ) else { return nil }
        return output.base64EncodedString()
    }

    fileprivate func handleAESDecrypt(
        _ dataBase64: String,
        _ keyBase64: String,
        _ ivBase64: String,
        _ mode: String,
        _ padding: Bool
    ) -> String? {
        guard let data = Data(base64Encoded: dataBase64, options: [.ignoreUnknownCharacters]),
              let key = Data(base64Encoded: keyBase64, options: [.ignoreUnknownCharacters]) else {
            return nil
        }
        let iv = Data(base64Encoded: ivBase64, options: [.ignoreUnknownCharacters]) ?? Data()
        guard let output = MusicFreeCrypto.aesDecrypt(
            data: data,
            key: key,
            iv: iv,
            mode: mode,
            padding: padding
        ) else { return nil }
        return output.base64EncodedString()
    }

    fileprivate func handleRandomBytesBase64(_ count: Int) -> String {
        MusicFreeCrypto.randomBytes(count).base64EncodedString()
    }
}

// MARK: - JavaScript bridge

@objc protocol MusicFreeRuntimeBridgeExports: JSExport {
    func httpRequest(_ id: Int, _ url: String, _ optionsJSON: String)
    func cancelHTTPRequest(_ id: Int)
    func resolveInvocation(_ id: Int, _ resultJSON: String)
    func rejectInvocation(_ id: Int, _ message: String)
    func scheduleTimer(_ id: Int, _ delayMs: Double)
    func cancelTimer(_ id: Int)
    func log(_ level: String, _ message: String)
    func hashBytes(_ algorithm: String, _ dataBase64: String) -> String
    func hmacBytes(_ algorithm: String, _ keyBase64: String, _ dataBase64: String) -> String
    func aesEncryptBytes(
        _ dataBase64: String,
        _ keyBase64: String,
        _ ivBase64: String,
        _ mode: String,
        _ padding: Bool
    ) -> String?
    func aesDecryptBytes(
        _ dataBase64: String,
        _ keyBase64: String,
        _ ivBase64: String,
        _ mode: String,
        _ padding: Bool
    ) -> String?
    func randomBytesBase64(_ count: Int) -> String
    func storageGet(_ key: String) -> String?
    func storageSet(_ key: String, _ value: String)
    func storageRemove(_ key: String)
    func storageClear()
}

final class MusicFreeRuntimeBridge: NSObject, MusicFreeRuntimeBridgeExports {
    weak var runtime: MusicFreeScriptRuntime?

    func httpRequest(_ id: Int, _ url: String, _ optionsJSON: String) {
        runtime?.handleHTTPRequest(id, url, optionsJSON)
    }

    func cancelHTTPRequest(_ id: Int) {
        runtime?.handleCancelHTTPRequest(id)
    }

    func resolveInvocation(_ id: Int, _ resultJSON: String) {
        runtime?.handleResolveInvocation(id, resultJSON)
    }

    func rejectInvocation(_ id: Int, _ message: String) {
        runtime?.handleRejectInvocation(id, message)
    }

    func scheduleTimer(_ id: Int, _ delayMs: Double) {
        runtime?.handleScheduleTimer(id, delayMs)
    }

    func cancelTimer(_ id: Int) {
        runtime?.handleCancelTimer(id)
    }

    func log(_ level: String, _ message: String) {
        runtime?.handleLog(level, message)
    }

    func hashBytes(_ algorithm: String, _ dataBase64: String) -> String {
        runtime?.handleHash(algorithm, dataBase64) ?? ""
    }

    func hmacBytes(_ algorithm: String, _ keyBase64: String, _ dataBase64: String) -> String {
        runtime?.handleHmac(algorithm, keyBase64, dataBase64) ?? ""
    }

    func aesEncryptBytes(
        _ dataBase64: String,
        _ keyBase64: String,
        _ ivBase64: String,
        _ mode: String,
        _ padding: Bool
    ) -> String? {
        runtime?.handleAESEncrypt(dataBase64, keyBase64, ivBase64, mode, padding)
    }

    func aesDecryptBytes(
        _ dataBase64: String,
        _ keyBase64: String,
        _ ivBase64: String,
        _ mode: String,
        _ padding: Bool
    ) -> String? {
        runtime?.handleAESDecrypt(dataBase64, keyBase64, ivBase64, mode, padding)
    }

    func randomBytesBase64(_ count: Int) -> String {
        runtime?.handleRandomBytesBase64(count) ?? ""
    }

    func storageGet(_ key: String) -> String? {
        runtime?.handleStorageGet(key)
    }

    func storageSet(_ key: String, _ value: String) {
        runtime?.handleStorageSet(key, value)
    }

    func storageRemove(_ key: String) {
        runtime?.handleStorageRemove(key)
    }

    func storageClear() {
        runtime?.handleStorageClear()
    }
}
