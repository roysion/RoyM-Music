import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum SourceClientError: LocalizedError {
    case invalidURL(String)
    case badStatus(Int)
    case emptyResponse
    case invalidJSON
    case invalidPayload(String)
    case missingItems(String)
    case emptyStreamURL
    case allMirrorsFailed(sourceName: String, lastMessage: String)
    case noEnabledMirrors(sourceName: String)

    var errorDescription: String? {
        switch self {
        case .invalidURL(let value):
            return String(localized: "无法生成请求地址：\(value)")
        case .badStatus(let code):
            return String(localized: "服务端返回 HTTP \(code)")
        case .emptyResponse:
            return String(localized: "服务端返回了空内容")
        case .invalidJSON:
            return String(localized: "响应不是有效的 JSON")
        case .invalidPayload(let message):
            return message
        case .missingItems(let path):
            return String(
                localized: "响应中找不到歌曲列表：\(path.isEmpty ? String(localized: "根路径") : path)"
            )
        case .emptyStreamURL:
            return String(localized: "音源没有返回可用的播放地址")
        case .allMirrorsFailed(let sourceName, let lastMessage):
            return String(localized: "「\(sourceName)」的所有线路都不可用：\(lastMessage)")
        case .noEnabledMirrors(let sourceName):
            return String(localized: "「\(sourceName)」没有启用任何线路")
        }
    }
}

struct ResolvedPlayback: Sendable {
    let url: URL
    let quality: AudioQuality?
    let sourceName: String
    let headers: [String: String]
}

struct SourceFailure: Identifiable, Hashable, Sendable {
    let sourceID: String
    let sourceName: String
    let message: String

    var id: String { sourceID }
}

struct SearchOutcome: Sendable {
    let tracks: [Track]
    let failures: [SourceFailure]
    let elapsed: TimeInterval
    let onlineSourceCount: Int
}

/// Renders endpoint templates and builds URLRequests for a mirror.
enum SourceRequestBuilder {
    static func makeRequest(
        source: MusicSourceConfig,
        mirror: SourceMirror,
        endpoint: SourceEndpoints.FlatRequest,
        variables: [String: String],
        timeout: TimeInterval = 20
    ) throws -> URLRequest {
        let renderedPath = render(endpoint.path, variables: variables, escaping: pathEscape)
        let base = mirror.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let fullURLString: String
        if renderedPath.hasPrefix("http://") || renderedPath.hasPrefix("https://") {
            fullURLString = renderedPath
        } else {
            fullURLString = base + (renderedPath.hasPrefix("/") ? renderedPath : "/" + renderedPath)
        }

        guard var components = URLComponents(string: fullURLString) else {
            throw SourceClientError.invalidURL(fullURLString)
        }

        if let query = endpoint.query, !query.isEmpty {
            var items = components.queryItems ?? []
            for key in query.keys.sorted() {
                let value = render(query[key] ?? "", variables: variables, escaping: { $0 })
                items.append(URLQueryItem(name: render(key, variables: variables, escaping: { $0 }), value: value))
            }
            components.queryItems = items
        }

        guard let url = components.url else {
            throw SourceClientError.invalidURL(fullURLString)
        }

        var request = URLRequest(url: url)
        request.httpMethod = endpoint.method.uppercased()
        request.timeoutInterval = timeout

        var headers = source.headers
        if let extra = endpoint.headers {
            for (key, value) in extra { headers[key] = value }
        }
        for (key, value) in headers {
            request.setValue(render(value, variables: variables, escaping: { $0 }), forHTTPHeaderField: key)
        }
        if request.value(forHTTPHeaderField: "Accept") == nil {
            request.setValue("application/json", forHTTPHeaderField: "Accept")
        }

        if let body = endpoint.body, !body.isEmpty {
            let rendered = render(body, variables: variables, escaping: jsonEscape)
            request.httpBody = rendered.data(using: .utf8)
            if request.value(forHTTPHeaderField: "Content-Type") == nil {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
        }
        return request
    }

    static func render(
        _ template: String,
        variables: [String: String],
        escaping: (String) -> String
    ) -> String {
        // Single pass: values that themselves contain "{id}" must not be
        // substituted again by a later key.
        let pattern = "\\{([^{}]+)\\}"
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return template
        }
        let ns = template as NSString
        let matches = regex.matches(in: template, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return template }
        var result = ""
        var cursor = 0
        for match in matches {
            if match.range.location > cursor {
                result += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            }
            let key = ns.substring(with: match.range(at: 1))
            result += escaping(variables[key] ?? "")
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length {
            result += ns.substring(with: NSRange(location: cursor, length: ns.length - cursor))
        }
        return result
    }

    /// Headers forwarded to AVURLAsset. API-specific headers such as Accept are
    /// removed so the CDN receives a clean media request.
    static func playbackHeaders(
        source: MusicSourceConfig,
        variables: [String: String]
    ) -> [String: String] {
        var merged = source.headers
        for (key, value) in source.endpoints.stream.headers ?? [:] {
            merged[key] = value
        }
        let blocked: Set<String> = [
            "accept", "accept-encoding", "content-type", "content-length",
            "connection", "host", "transfer-encoding"
        ]
        var result: [String: String] = [:]
        for (key, value) in merged where !blocked.contains(key.lowercased()) {
            result[key] = render(value, variables: variables, escaping: { $0 })
        }
        return result
    }

    static func resolveURL(_ raw: String, against baseURL: URL) -> URL? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if value.hasPrefix("//") {
            value = (baseURL.scheme ?? "https") + ":" + value
        }
        if let url = URL(string: value), let scheme = url.scheme, !scheme.isEmpty {
            return url
        }
        return URL(string: value, relativeTo: baseURL)?.absoluteURL
    }

    private static let pathEscapeAllowance: CharacterSet = {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#%")
        return allowed
    }()

    private static func pathEscape(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: pathEscapeAllowance) ?? value
    }

    private static func jsonEscape(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value], options: []),
              let encoded = String(data: data, encoding: .utf8),
              encoded.hasPrefix("["), encoded.hasSuffix("]") else {
            return value
        }
        return String(encoded.dropFirst().dropLast())
    }
}
