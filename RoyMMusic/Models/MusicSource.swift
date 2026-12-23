import Foundation

enum SourceValidationError: LocalizedError {
    case invalid(String)

    var errorDescription: String? {
        switch self {
        case .invalid(let message): return message
        }
    }
}

enum DurationUnit: String, Codable, Hashable, Sendable {
    case seconds
    case milliseconds
}

struct FieldMapping: Codable, Hashable, Sendable {
    var id: String
    var title: String
    var artist: String
    var album: String?
    var cover: String?
    var duration: String?
    var durationUnit: DurationUnit

    init(
        id: String = "id",
        title: String = "title",
        artist: String = "artist",
        album: String? = nil,
        cover: String? = nil,
        duration: String? = nil,
        durationUnit: DurationUnit = .seconds
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.cover = cover
        self.duration = duration
        self.durationUnit = durationUnit
    }

    enum CodingKeys: String, CodingKey {
        case id, title, artist, album, cover, duration, durationUnit
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? "id"
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? "title"
        artist = try container.decodeIfPresent(String.self, forKey: .artist) ?? "artist"
        album = try container.decodeIfPresent(String.self, forKey: .album)
        cover = try container.decodeIfPresent(String.self, forKey: .cover)
        duration = try container.decodeIfPresent(String.self, forKey: .duration)
        let unit = (try container.decodeIfPresent(String.self, forKey: .durationUnit) ?? "seconds").lowercased()
        switch unit {
        case "ms", "millisecond", "milliseconds":
            durationUnit = .milliseconds
        default:
            durationUnit = .seconds
        }
    }
}

struct HealthEndpoint: Codable, Hashable, Sendable {
    var method: String?
    var path: String
    var query: [String: String]?
    var headers: [String: String]?
    var body: String?

    init(
        method: String? = "GET",
        path: String = "/",
        query: [String: String]? = nil,
        headers: [String: String]? = nil,
        body: String? = nil
    ) {
        self.method = method
        self.path = path
        self.query = query
        self.headers = headers
        self.body = body
    }

    enum CodingKeys: String, CodingKey {
        case method, path, query, headers, body
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        method = try container.decodeIfPresent(String.self, forKey: .method)
        path = try container.decodeIfPresent(String.self, forKey: .path) ?? "/"
        query = try container.decodeIfPresent([String: String].self, forKey: .query)
        headers = try container.decodeIfPresent([String: String].self, forKey: .headers)
        body = try container.decodeIfPresent(String.self, forKey: .body)
    }
}

struct SearchEndpoint: Codable, Hashable, Sendable {
    var method: String?
    var path: String
    var query: [String: String]?
    var headers: [String: String]?
    var body: String?
    var itemsPath: String
    var fields: FieldMapping

    init(
        method: String? = "GET",
        path: String = "/search",
        query: [String: String]? = nil,
        headers: [String: String]? = nil,
        body: String? = nil,
        itemsPath: String = "data",
        fields: FieldMapping = FieldMapping()
    ) {
        self.method = method
        self.path = path
        self.query = query
        self.headers = headers
        self.body = body
        self.itemsPath = itemsPath
        self.fields = fields
    }

    enum CodingKeys: String, CodingKey {
        case method, path, query, headers, body, itemsPath, fields
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        method = try container.decodeIfPresent(String.self, forKey: .method)
        path = try container.decodeIfPresent(String.self, forKey: .path) ?? "/search"
        query = try container.decodeIfPresent([String: String].self, forKey: .query)
        headers = try container.decodeIfPresent([String: String].self, forKey: .headers)
        body = try container.decodeIfPresent(String.self, forKey: .body)
        itemsPath = try container.decodeIfPresent(String.self, forKey: .itemsPath) ?? "data"
        fields = try container.decodeIfPresent(FieldMapping.self, forKey: .fields) ?? FieldMapping()
    }
}

struct StreamEndpoint: Codable, Hashable, Sendable {
    var method: String?
    var path: String
    var query: [String: String]?
    var headers: [String: String]?
    var body: String?
    /// Dot path to the audio URL. Leave empty when the endpoint responds with a
    /// plain-text URL instead of JSON.
    var urlPath: String

    init(
        method: String? = "GET",
        path: String = "/stream/{id}",
        query: [String: String]? = nil,
        headers: [String: String]? = nil,
        body: String? = nil,
        urlPath: String = "data.url"
    ) {
        self.method = method
        self.path = path
        self.query = query
        self.headers = headers
        self.body = body
        self.urlPath = urlPath
    }

    enum CodingKeys: String, CodingKey {
        case method, path, query, headers, body, urlPath
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        method = try container.decodeIfPresent(String.self, forKey: .method)
        path = try container.decodeIfPresent(String.self, forKey: .path) ?? "/stream/{id}"
        query = try container.decodeIfPresent([String: String].self, forKey: .query)
        headers = try container.decodeIfPresent([String: String].self, forKey: .headers)
        body = try container.decodeIfPresent(String.self, forKey: .body)
        urlPath = try container.decodeIfPresent(String.self, forKey: .urlPath) ?? "data.url"
    }
}

struct LyricEndpoint: Codable, Hashable, Sendable {
    var method: String?
    var path: String
    var query: [String: String]?
    var headers: [String: String]?
    var body: String?
    /// Dot path to the LRC text. Leave empty when the endpoint responds with raw LRC.
    var lyricPath: String
    var translationPath: String?

    init(
        method: String? = "GET",
        path: String = "/lyric/{id}",
        query: [String: String]? = nil,
        headers: [String: String]? = nil,
        body: String? = nil,
        lyricPath: String = "data.lyric",
        translationPath: String? = nil
    ) {
        self.method = method
        self.path = path
        self.query = query
        self.headers = headers
        self.body = body
        self.lyricPath = lyricPath
        self.translationPath = translationPath
    }

    enum CodingKeys: String, CodingKey {
        case method, path, query, headers, body, lyricPath, translationPath
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        method = try container.decodeIfPresent(String.self, forKey: .method)
        path = try container.decodeIfPresent(String.self, forKey: .path) ?? "/lyric/{id}"
        query = try container.decodeIfPresent([String: String].self, forKey: .query)
        headers = try container.decodeIfPresent([String: String].self, forKey: .headers)
        body = try container.decodeIfPresent(String.self, forKey: .body)
        lyricPath = try container.decodeIfPresent(String.self, forKey: .lyricPath) ?? "data.lyric"
        translationPath = try container.decodeIfPresent(String.self, forKey: .translationPath)
    }
}

struct SourceEndpoints: Codable, Hashable, Sendable {
    var health: HealthEndpoint?
    var search: SearchEndpoint
    var stream: StreamEndpoint
    var lyric: LyricEndpoint?

    init(
        health: HealthEndpoint? = nil,
        search: SearchEndpoint,
        stream: StreamEndpoint,
        lyric: LyricEndpoint? = nil
    ) {
        self.health = health
        self.search = search
        self.stream = stream
        self.lyric = lyric
    }

    enum CodingKeys: String, CodingKey {
        case health, search, stream, lyric
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        health = try container.decodeIfPresent(HealthEndpoint.self, forKey: .health)
        search = try container.decode(SearchEndpoint.self, forKey: .search)
        stream = try container.decode(StreamEndpoint.self, forKey: .stream)
        lyric = try container.decodeIfPresent(LyricEndpoint.self, forKey: .lyric)
    }
}

struct SourceMirror: Identifiable, Codable, Hashable, Sendable {
    var name: String
    var baseURL: String
    var enabled: Bool

    var id: String { baseURL }

    init(name: String, baseURL: String, enabled: Bool = true) {
        self.name = name
        self.baseURL = baseURL
        self.enabled = enabled
    }

    enum CodingKeys: String, CodingKey {
        case name, baseURL, enabled
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name)
            ?? String(localized: "线路")
        baseURL = try container.decode(String.self, forKey: .baseURL)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }
}

struct MusicSourceConfig: Identifiable, Codable, Hashable, Sendable {
    var schemaVersion: Int
    var id: String
    var name: String
    var version: String
    var author: String
    var summary: String
    var homepage: String?
    var icon: String
    var tintHex: String
    var qualities: [AudioQuality]
    var headers: [String: String]
    var mirrors: [SourceMirror]
    var endpoints: SourceEndpoints

    init(
        schemaVersion: Int = 1,
        id: String,
        name: String,
        version: String = "1.0.0",
        author: String = "",
        summary: String = "",
        homepage: String? = nil,
        icon: String = "waveform",
        tintHex: String = "#FF6B8B",
        qualities: [AudioQuality] = [.standard, .high],
        headers: [String: String] = [:],
        mirrors: [SourceMirror],
        endpoints: SourceEndpoints
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.name = name
        self.version = version
        self.author = author
        self.summary = summary
        self.homepage = homepage
        self.icon = icon
        self.tintHex = tintHex
        self.qualities = qualities
        self.headers = headers
        self.mirrors = mirrors
        self.endpoints = endpoints
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion, id, name, version, author
        case summary = "description"
        case homepage, icon, tintHex, qualities, headers, mirrors, endpoints
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        version = try container.decodeIfPresent(String.self, forKey: .version) ?? "1.0.0"
        author = try container.decodeIfPresent(String.self, forKey: .author) ?? ""
        summary = try container.decodeIfPresent(String.self, forKey: .summary) ?? ""
        homepage = try container.decodeIfPresent(String.self, forKey: .homepage)
        icon = try container.decodeIfPresent(String.self, forKey: .icon) ?? "waveform"
        tintHex = try container.decodeIfPresent(String.self, forKey: .tintHex) ?? "#FF6B8B"
        qualities = try container.decodeIfPresent([AudioQuality].self, forKey: .qualities) ?? [.standard, .high]
        headers = try container.decodeIfPresent([String: String].self, forKey: .headers) ?? [:]
        mirrors = try container.decodeIfPresent([SourceMirror].self, forKey: .mirrors) ?? []
        endpoints = try container.decode(SourceEndpoints.self, forKey: .endpoints)
    }

    var iconSymbol: String {
        let trimmed = icon.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "waveform" : trimmed
    }
}

extension MusicSourceConfig {
    static let demoSourceID = "demo"

    /// Validates the configuration, normalizes harmless differences (URL slashes,
    /// method casing, empty names) and returns a canonical copy.
    func validated() throws -> MusicSourceConfig {
        guard schemaVersion == 1 else {
            throw SourceValidationError.invalid(
                String(localized: "不支持的配置版本 \(schemaVersion)，当前仅支持 schemaVersion: 1。")
            )
        }

        var copy = self
        copy.id = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        copy.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.version = version.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.author = author.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.summary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.homepage = homepage?.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.headers = headers.filter { !$0.key.isBlank }
        copy.tintHex = tintHex.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !copy.id.isEmpty else {
            throw SourceValidationError.invalid(String(localized: "缺少音源 id。"))
        }
        guard copy.id.range(of: "^[a-z0-9][a-z0-9._-]{0,48}$", options: .regularExpression) != nil else {
            throw SourceValidationError.invalid(
                String(localized: "音源 id 只能包含小写字母、数字、点、下划线和连字符，且需以字母或数字开头。")
            )
        }
        guard copy.id != MusicSourceConfig.demoSourceID else {
            throw SourceValidationError.invalid(
                String(localized: "id「demo」为内置示例音源保留，请换一个 id。")
            )
        }
        guard !copy.name.isEmpty else {
            throw SourceValidationError.invalid(String(localized: "缺少音源名称 name。"))
        }
        guard copy.name.count <= 40 else {
            throw SourceValidationError.invalid(String(localized: "音源名称请控制在 40 个字符以内。"))
        }

        var normalizedQualities: [AudioQuality] = []
        for quality in qualities where !normalizedQualities.contains(quality) {
            normalizedQualities.append(quality)
        }
        guard !normalizedQualities.isEmpty else {
            throw SourceValidationError.invalid(String(localized: "qualities 至少需要包含一种音质。"))
        }
        copy.qualities = normalizedQualities

        guard !mirrors.isEmpty else {
            throw SourceValidationError.invalid(String(localized: "至少需要配置一条线路 mirrors。"))
        }

        var normalizedMirrors: [SourceMirror] = []
        var seenURLs: Set<String> = []
        for (index, mirror) in mirrors.enumerated() {
            var trimmedName = mirror.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedName.isEmpty { trimmedName = String(localized: "线路 \(index + 1)") }
            var base = mirror.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            while base.hasSuffix("/") { base.removeLast() }
            guard let components = URLComponents(string: base),
                  let scheme = components.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  let host = components.host, !host.isEmpty else {
                throw SourceValidationError.invalid(
                    String(localized: "线路「\(trimmedName)」的 baseURL 不是有效的 http/https 地址。")
                )
            }
            guard seenURLs.insert(base).inserted else {
                throw SourceValidationError.invalid(String(localized: "线路地址重复：\(base)"))
            }
            normalizedMirrors.append(SourceMirror(name: trimmedName, baseURL: base, enabled: mirror.enabled))
        }
        copy.mirrors = normalizedMirrors
        guard copy.mirrors.contains(where: { $0.enabled }) else {
            throw SourceValidationError.invalid(String(localized: "至少需要启用一条线路。"))
        }

        copy.endpoints = try copy.endpoints.validated()
        return copy
    }
}

extension SourceEndpoints {
    func validated() throws -> SourceEndpoints {
        var copy = self

        guard !search.path.isBlank else {
            throw SourceValidationError.invalid(String(localized: "search.path 不能为空。"))
        }
        guard !search.fields.id.isBlank, !search.fields.title.isBlank, !search.fields.artist.isBlank else {
            throw SourceValidationError.invalid(
                String(localized: "search.fields 中的 id、title、artist 映射不能为空。")
            )
        }
        guard !stream.path.isBlank else {
            throw SourceValidationError.invalid(String(localized: "stream.path 不能为空。"))
        }

        copy.health = health.map { endpoint in
            var value = endpoint
            value.method = (endpoint.method ?? "GET").uppercased()
            value.path = endpoint.path.isBlank ? "/" : endpoint.path
            return value
        }
        copy.search.method = (search.method ?? "GET").uppercased()
        copy.search.itemsPath = search.itemsPath.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.stream.method = (stream.method ?? "GET").uppercased()
        copy.stream.urlPath = stream.urlPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if var lyric = lyric {
            lyric.method = (lyric.method ?? "GET").uppercased()
            lyric.lyricPath = lyric.lyricPath.trimmingCharacters(in: .whitespacesAndNewlines)
            lyric.translationPath = lyric.translationPath?.trimmingCharacters(in: .whitespacesAndNewlines)
            copy.lyric = lyric
        }
        return copy
    }
}

enum EndpointKind {
    case health
    case search
    case stream
    case lyric
}

extension SourceEndpoints {
    /// A flat request description shared by the networking layer.
    struct FlatRequest {
        var method: String
        var path: String
        var query: [String: String]?
        var headers: [String: String]?
        var body: String?
    }

    func request(for kind: EndpointKind) -> FlatRequest? {
        switch kind {
        case .health:
            guard let health else { return nil }
            return FlatRequest(
                method: health.method ?? "GET",
                path: health.path,
                query: health.query,
                headers: health.headers,
                body: health.body
            )
        case .search:
            return FlatRequest(
                method: search.method ?? "GET",
                path: search.path,
                query: search.query,
                headers: search.headers,
                body: search.body
            )
        case .stream:
            return FlatRequest(
                method: stream.method ?? "GET",
                path: stream.path,
                query: stream.query,
                headers: stream.headers,
                body: stream.body
            )
        case .lyric:
            guard let lyric else { return nil }
            return FlatRequest(
                method: lyric.method ?? "GET",
                path: lyric.path,
                query: lyric.query,
                headers: lyric.headers,
                body: lyric.body
            )
        }
    }
}

extension MusicSourceConfig {
    static let sampleJSON: String = """
    {
      "schemaVersion": 1,
      "id": "my-cloud-library",
      "name": "我的云端曲库",
      "version": "1.0.0",
      "author": "me",
      "description": "自建音乐 API 音源，支持多线路自动选路",
      "icon": "externaldrive.connected.to.line.below",
      "tintHex": "#FF7A59",
      "qualities": ["128k", "320k", "flac"],
      "headers": {
        "Accept": "application/json"
      },
      "mirrors": [
        {
          "name": "局域网主线路",
          "baseURL": "http://192.168.1.100:8787"
        },
        {
          "name": "备用线路",
          "baseURL": "http://192.168.1.101:8787"
        }
      ],
      "endpoints": {
        "health": {
          "method": "GET",
          "path": "/health"
        },
        "search": {
          "method": "GET",
          "path": "/api/search",
          "query": {
            "q": "{query}",
            "limit": "{limit}"
          },
          "itemsPath": "data.items",
          "fields": {
            "id": "id",
            "title": "title",
            "artist": "artist",
            "album": "album",
            "cover": "cover",
            "duration": "duration",
            "durationUnit": "seconds"
          }
        },
        "stream": {
          "method": "GET",
          "path": "/api/stream/{id}",
          "query": {
            "quality": "{quality}"
          },
          "urlPath": "data.url"
        },
        "lyric": {
          "method": "GET",
          "path": "/api/lyric/{id}",
          "lyricPath": "data.lyric",
          "translationPath": "data.translation"
        }
      }
    }
    """

    var prettyJSON: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self),
              let string = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return string
    }
}
