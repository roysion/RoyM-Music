import Foundation

// MARK: - Runtime state

enum MusicFreeSourceState: Equatable, Sendable {
    case idle
    case initializing
    case ready
    case failed(String)
}

// MARK: - Metadata, record and item

/// Metadata declared by a MusicFree plugin through `module.exports`.
struct MusicFreeSourceMetadata: Codable, Hashable, Sendable {
    /// The plugin's `platform` value. MusicFree treats it as the plugin identity.
    var platform: String
    /// The plugin's `name` (falls back to `platform`); used for display when a
    /// subscription did not provide its own name.
    var name: String
    var version: String
    var author: String
    var description: String
    var homepage: String
    var srcURL: String?

    init(
        platform: String,
        name: String? = nil,
        version: String = "0.0.0",
        author: String = "",
        description: String = "",
        homepage: String = "",
        srcURL: String? = nil
    ) {
        self.platform = platform
        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.name = trimmedName.isEmpty ? platform : trimmedName
        self.version = version
        self.author = author
        self.description = description
        self.homepage = homepage
        self.srcURL = srcURL
    }

    enum CodingKeys: String, CodingKey {
        case platform, name, version, author, description, homepage, srcURL
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let platform = (try container.decodeIfPresent(String.self, forKey: .platform) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (try container.decodeIfPresent(String.self, forKey: .name) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.platform = platform
        self.name = name.isEmpty ? platform : name
        self.version = try container.decodeIfPresent(String.self, forKey: .version) ?? "0.0.0"
        self.author = try container.decodeIfPresent(String.self, forKey: .author) ?? ""
        self.description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
        self.homepage = try container.decodeIfPresent(String.self, forKey: .homepage) ?? ""
        self.srcURL = try container.decodeIfPresent(String.self, forKey: .srcURL)
    }
}

/// One user-fillable variable declared by a MusicFree plugin through
/// `module.exports.userVariables`. Values are stored per plugin record and
/// injected into the plugin runtime's `env.getUserVariables()`.
struct MusicFreeUserVariable: Codable, Hashable, Identifiable, Sendable {
    /// Identifier used as the key in `env.getUserVariables()`.
    var key: String
    /// Human-readable label shown in the editor.
    var name: String
    var hint: String?
    /// Plugin-declared type, e.g. "string", "number", "boolean" or "password".
    var type: String?
    /// Explicit masking request from the plugin.
    var secure: Bool?
    /// Optional default value; used as an editor placeholder.
    var defaultValue: String?

    var id: String { key }

    init(
        key: String,
        name: String? = nil,
        hint: String? = nil,
        type: String? = nil,
        secure: Bool? = nil,
        defaultValue: String? = nil
    ) {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        self.key = trimmedKey
        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.name = trimmedName.isEmpty ? trimmedKey : trimmedName
        self.hint = hint
        self.type = type
        self.secure = secure
        self.defaultValue = defaultValue
    }

    enum CodingKeys: String, CodingKey {
        case key, name, hint, type, secure, defaultValue
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let key = (try container.decodeIfPresent(String.self, forKey: .key) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.key = key
        let name = (try container.decodeIfPresent(String.self, forKey: .name) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = name.isEmpty ? key : name
        self.hint = try container.decodeIfPresent(String.self, forKey: .hint)
        self.type = try container.decodeIfPresent(String.self, forKey: .type)
        self.secure = try container.decodeIfPresent(Bool.self, forKey: .secure)
        self.defaultValue = try container.decodeIfPresent(String.self, forKey: .defaultValue)
    }

    /// Label used by the editor and accessibility labels.
    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? key : trimmed
    }

    private var labelText: String {
        [key, name].joined(separator: " ").lowercased()
    }

    private var searchableText: String {
        [key, name, hint ?? ""].joined(separator: " ").lowercased()
    }

    /// Cookie-like values can be very long, so they get a multiline editor.
    var prefersMultilineInput: Bool {
        let loweredType = (type ?? "").lowercased()
        if loweredType == "textarea" || loweredType == "multiline" || loweredType == "cookie" {
            return true
        }
        return labelText.contains("cookie")
    }

    /// Token/password-like variables are masked unless the user reveals them.
    var isSensitive: Bool {
        if secure == true { return true }
        let loweredType = (type ?? "").lowercased()
        if ["password", "secret", "token", "secure"].contains(loweredType) { return true }
        return ["cookie", "token", "authorization", "auth", "ticket", "secret", "password"].contains {
            searchableText.contains($0)
        }
    }

    /// Sensitive values that are not cookie-like use a single-line masked
    /// field; multiline values use a vertical text field instead.
    var usesSecureField: Bool {
        isSensitive && !prefersMultilineInput
    }
}

/// A persisted MusicFree plugin. `rawScript` is the complete CommonJS source.
struct MusicFreeSourceRecord: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var metadata: MusicFreeSourceMetadata
    var rawScript: String
    var sourceURL: String?
    var enabled: Bool
    var addedAt: Date
    /// The plugin's `supportedSearchType` values. An empty array means the
    /// plugin did not declare a restriction (MusicFree treats that as "all").
    var supportedSearchTypes: [String]
    /// The plugin's `supportedQualities` / `qualitys` values, e.g. 128k, 320k,
    /// flac, flac24bit, hires, master. Empty for official-protocol plugins.
    var qualitys: [String]
    /// Function names exported by the plugin (search, getMediaSource, ...).
    var methodNames: [String]
    /// Full `userVariables` descriptors exported by the plugin.
    var userVariableDescriptors: [MusicFreeUserVariable]
    /// User-filled values for those variables, keyed by `key`.
    var userVariables: [String: String]
    /// Display name supplied by a MusicFree subscription, when there was one.
    var subscriptionName: String?
    /// The subscription URL this plugin was imported from, when applicable.
    var subscriptionURL: String?

    init(
        id: UUID = UUID(),
        metadata: MusicFreeSourceMetadata,
        rawScript: String,
        sourceURL: String? = nil,
        enabled: Bool = true,
        addedAt: Date = Date(),
        supportedSearchTypes: [String] = [],
        qualitys: [String] = [],
        methodNames: [String] = [],
        userVariableDescriptors: [MusicFreeUserVariable] = [],
        userVariables: [String: String] = [:],
        subscriptionName: String? = nil,
        subscriptionURL: String? = nil
    ) {
        self.id = id
        self.metadata = metadata
        self.rawScript = rawScript
        self.sourceURL = sourceURL
        self.enabled = enabled
        self.addedAt = addedAt
        self.supportedSearchTypes = supportedSearchTypes
        self.qualitys = qualitys
        self.methodNames = methodNames
        self.userVariableDescriptors = userVariableDescriptors
        self.userVariables = userVariables
        self.subscriptionName = subscriptionName
        self.subscriptionURL = subscriptionURL
    }

    enum CodingKeys: String, CodingKey {
        case id, metadata, rawScript, sourceURL, enabled, addedAt
        case supportedSearchTypes, qualitys, methodNames
        case userVariableDescriptors, userVariables
        case subscriptionName, subscriptionURL
    }

    /// Legacy records only persisted the variable keys. Decode them separately
    /// so they do not get re-encoded as a second source of truth.
    private enum LegacyCodingKeys: String, CodingKey {
        case userVariableKeys
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        metadata = try container.decodeIfPresent(MusicFreeSourceMetadata.self, forKey: .metadata)
            ?? MusicFreeSourceMetadata(platform: "")
        rawScript = try container.decodeIfPresent(String.self, forKey: .rawScript) ?? ""
        sourceURL = try container.decodeIfPresent(String.self, forKey: .sourceURL)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        addedAt = try container.decodeIfPresent(Date.self, forKey: .addedAt) ?? Date()
        supportedSearchTypes = try container.decodeIfPresent([String].self, forKey: .supportedSearchTypes) ?? []
        qualitys = try container.decodeIfPresent([String].self, forKey: .qualitys) ?? []
        methodNames = try container.decodeIfPresent([String].self, forKey: .methodNames) ?? []
        if let descriptors = try? container.decode(
            [MusicFreeUserVariable].self,
            forKey: .userVariableDescriptors
        ) {
            userVariableDescriptors = descriptors.filter { !$0.key.isEmpty }
        } else {
            userVariableDescriptors = []
        }
        if let values = try? container.decode([String: String].self, forKey: .userVariables) {
            userVariables = values
        } else {
            userVariables = [:]
        }
        if userVariableDescriptors.isEmpty {
            let legacyContainer = try decoder.container(keyedBy: LegacyCodingKeys.self)
            let legacyKeys = (try? legacyContainer.decode([String].self, forKey: .userVariableKeys)) ?? []
            let fallbackKeys = legacyKeys.isEmpty
                ? userVariables.keys.sorted()
                : legacyKeys
            var seenKeys: Set<String> = []
            userVariableDescriptors = fallbackKeys.compactMap { rawKey in
                let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !key.isEmpty, seenKeys.insert(key).inserted else { return nil }
                return MusicFreeUserVariable(key: key)
            }
        }
        subscriptionName = try container.decodeIfPresent(String.self, forKey: .subscriptionName)
        subscriptionURL = try container.decodeIfPresent(String.self, forKey: .subscriptionURL)
    }

    static let sourceIDPrefix = "mf-"

    static func registrySourceID(for id: UUID) -> String {
        sourceIDPrefix + id.uuidString.lowercased()
    }

    static func scriptID(fromRegistrySourceID sourceID: String) -> UUID? {
        guard sourceID.hasPrefix(sourceIDPrefix) else { return nil }
        return UUID(uuidString: String(sourceID.dropFirst(sourceIDPrefix.count)))
    }

    var registrySourceID: String {
        MusicFreeSourceRecord.registrySourceID(for: id)
    }

    var displayName: String {
        let subscription = subscriptionName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !subscription.isEmpty { return subscription }
        let declared = metadata.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !declared.isEmpty { return declared }
        return metadata.platform
    }

    var supportsMusicSearch: Bool {
        let types = supportedSearchTypes
        if !types.isEmpty {
            let searchesMusic = types.contains { $0.caseInsensitiveCompare("music") == .orderedSame }
            if !searchesMusic { return false }
        }
        if !methodNames.isEmpty, !methodNames.contains("search") { return false }
        return true
    }

    var availableQualities: [AudioQuality] {
        MusicFreeQualityMapper.availableQualities(
            itemQualityKeys: [],
            pluginQualitys: qualitys
        )
    }
}

/// Live state for one installed plugin. Transient errors are not persisted.
struct MusicFreeSourceItem: Identifiable, Equatable, Sendable {
    var record: MusicFreeSourceRecord
    var state: MusicFreeSourceState = .idle
    var lastError: String?
    var lastPlaybackError: String?

    var id: UUID { record.id }
    var displayName: String { record.displayName }
    var searchTypes: [String] { record.supportedSearchTypes }
    var qualitys: [String] { record.qualitys }
    var userVariableDescriptors: [MusicFreeUserVariable] { record.userVariableDescriptors }
    var userVariables: [String: String] { record.userVariables }
    var availableQualities: [AudioQuality] { record.availableQualities }
    var supportsMusicSearch: Bool { record.supportsMusicSearch }
    var enabled: Bool { record.enabled }
    var isReady: Bool { state == .ready }
    var isEnabled: Bool { record.enabled }
    var hasUserVariables: Bool { !record.userVariableDescriptors.isEmpty }
    var filledUserVariableCount: Int {
        record.userVariableDescriptors.filter { descriptor in
            let value = record.userVariables[descriptor.key]?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return !value.isEmpty
        }.count
    }
    var lastErrorDescription: String? {
        if case .failed(let message) = state { return message }
        return lastError
    }
}

// MARK: - Track payload

/// What a `TrackCandidate` needs in order to ask a MusicFree plugin for a
/// stream or lyric later: the owning plugin and the complete item returned by
/// `search` (including plugin-specific fields such as `_src`).
struct MusicFreeTrackPayload: Codable, Hashable, Sendable {
    var scriptID: UUID
    var itemJSON: String
}

// MARK: - Plugin manifest

struct MusicFreePluginManifest: Equatable, Sendable {
    var platform: String
    var name: String
    var version: String
    var author: String
    var description: String
    var homepage: String
    var srcURL: String?
    var supportedSearchTypes: [String]
    var qualitys: [String]
    var methodNames: [String]
    var userVariableKeys: [String]
    /// Full user variable descriptors exported by the plugin, in declared order.
    var userVariables: [MusicFreeUserVariable] = []

    var metadata: MusicFreeSourceMetadata {
        MusicFreeSourceMetadata(
            platform: platform,
            name: name,
            version: version,
            author: author,
            description: description,
            homepage: homepage,
            srcURL: srcURL
        )
    }
}

// MARK: - Search outcome and import summaries

struct MusicFreeImportResultEntry: Identifiable, Hashable, Sendable {
    let id: UUID
    let label: String
    let url: String?
    let name: String?
    let platform: String?
    let version: String?
    let succeeded: Bool
    let replacedExisting: Bool
    let message: String?

    init(
        id: UUID = UUID(),
        label: String,
        url: String? = nil,
        name: String? = nil,
        platform: String? = nil,
        version: String? = nil,
        succeeded: Bool,
        replacedExisting: Bool = false,
        message: String? = nil
    ) {
        self.id = id
        self.label = label
        self.url = url
        self.name = name
        self.platform = platform
        self.version = version
        self.succeeded = succeeded
        self.replacedExisting = replacedExisting
        self.message = message
    }
}

struct MusicFreeSubscriptionImportResult: Equatable, Sendable {
    let title: String?
    let sourceURL: String?
    let entries: [MusicFreeImportResultEntry]

    var totalCount: Int { entries.count }
    var succeededCount: Int { entries.filter { $0.succeeded }.count }
    var failedCount: Int { totalCount - succeededCount }
    var replacedCount: Int { entries.filter { $0.replacedExisting }.count }
    var failureMessages: [String] {
        entries.compactMap { entry in
            guard !entry.succeeded else { return nil }
            return "\(entry.label)：\(entry.message ?? String(localized: "未知错误"))"
        }
    }
}

// MARK: - Subscription parsing

struct MusicFreeSubscriptionEntry: Hashable, Sendable {
    let name: String?
    let urlString: String
    let resolvedURL: URL?
    let version: String?
    let label: String
}

struct MusicFreeSubscription: Sendable {
    let title: String?
    let entries: [MusicFreeSubscriptionEntry]
}

enum MusicFreeSubscriptionParser {
    /// Supports root arrays, `{ "plugins": [...] }` and
    /// `{ "data": { "plugins": [...] } }` (also `{ "data": [...] }`).
    static func parse(data: Data, baseURL: URL?) throws -> MusicFreeSubscription {
        let root: Any
        do {
            var payload = data
            if payload.count >= 3, payload[payload.startIndex] == 0xEF,
               payload[payload.startIndex + 1] == 0xBB,
               payload[payload.startIndex + 2] == 0xBF {
                payload = Data(payload.dropFirst(3))
            }
            root = try JSONSerialization.jsonObject(with: payload, options: [.fragmentsAllowed])
        } catch {
            throw MusicFreeImportError.invalidSubscription(
                String(localized: "订阅内容不是有效的 JSON。请确认链接指向 MusicFree 订阅文件。")
            )
        }

        var rawPlugins: [Any]?
        var title: String?
        if let array = root as? [Any] {
            rawPlugins = array
        } else if let dictionary = root as? [String: Any] {
            title = firstString(dictionary["desc"], dictionary["description"], dictionary["name"])
            if let plugins = dictionary["plugins"] as? [Any] {
                rawPlugins = plugins
            } else if let dataObject = dictionary["data"] as? [String: Any] {
                if title == nil {
                    title = firstString(dataObject["desc"], dataObject["description"], dataObject["name"])
                }
                if let plugins = dataObject["plugins"] as? [Any] {
                    rawPlugins = plugins
                } else if let array = dataObject["data"] as? [Any] {
                    rawPlugins = array
                }
            } else if let array = dictionary["data"] as? [Any] {
                rawPlugins = array
            }
        }

        guard let rawPlugins else {
            throw MusicFreeImportError.invalidSubscription(
                String(localized: "无法识别订阅文件结构（需要根数组、plugins 数组或 data.plugins 数组）。")
            )
        }

        var entries: [MusicFreeSubscriptionEntry] = []
        var seenURLs: Set<String> = []
        for (index, rawPlugin) in rawPlugins.enumerated() {
            var name: String?
            var urlString = ""
            var version: String?
            if let text = rawPlugin as? String {
                urlString = text
            } else if let dictionary = rawPlugin as? [String: Any] {
                urlString = firstString(
                    dictionary["url"],
                    dictionary["srcUrl"],
                    dictionary["scriptUrl"],
                    dictionary["link"]
                ) ?? ""
                name = firstString(dictionary["name"], dictionary["title"])
                version = scalarString(dictionary["version"])
            }

            let trimmedURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolved = resolvedPluginURL(trimmedURL, relativeTo: baseURL)
            if let resolved {
                let key = resolved.absoluteString
                if !seenURLs.insert(key).inserted { continue }
            } else if !trimmedURL.isEmpty {
                // A syntactically present but invalid URL is surfaced as a
                // per-entry failure instead of aborting the whole import.
                let label = name?.trimmingCharacters(in: .whitespacesAndNewlines)
                let effectiveLabel = (label?.isEmpty == false ? label! : trimmedURL)
                entries.append(
                    MusicFreeSubscriptionEntry(
                        name: name,
                        urlString: trimmedURL,
                        resolvedURL: nil,
                        version: version,
                        label: effectiveLabel
                    )
                )
                continue
            }

            let rawLabel = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let fallbackLabel: String
            if let resolved {
                let component = resolved.lastPathComponent
                fallbackLabel = component.isEmpty ? resolved.host ?? resolved.absoluteString : component
            } else {
                fallbackLabel = String(localized: "插件 \(index + 1)")
            }
            entries.append(
                MusicFreeSubscriptionEntry(
                    name: name,
                    urlString: trimmedURL,
                    resolvedURL: resolved,
                    version: version,
                    label: rawLabel.isEmpty ? fallbackLabel : rawLabel
                )
            )
        }
        return MusicFreeSubscription(title: title, entries: entries)
    }

    private static func resolvedPluginURL(_ raw: String, relativeTo baseURL: URL?) -> URL? {
        guard !raw.isEmpty else { return nil }
        if raw.hasPrefix("//") {
            if let scheme = baseURL?.scheme, let url = URL(string: scheme + ":" + raw) {
                return isHTTPURL(url) ? url : nil
            }
            return nil
        }
        if let direct = URL(string: raw), direct.scheme != nil {
            return isHTTPURL(direct) ? direct : nil
        }
        if let baseURL, let relative = URL(string: raw, relativeTo: baseURL) {
            let absolute = relative.absoluteURL
            return isHTTPURL(absolute) ? absolute : nil
        }
        return nil
    }

    private static func isHTTPURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            return false
        }
        return true
    }

    private static func firstString(_ values: Any?...) -> String? {
        for value in values {
            if let text = value as? String {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }

    private static func scalarString(_ value: Any?) -> String? {
        if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let number = value as? NSNumber {
            return number.stringValue
        }
        return nil
    }
}

// MARK: - Quality mapping

/// Maps MusicFree's quality identifiers to RoyMMusic's four playback tiers.
///
/// Two ecosystems are in use:
/// - the official protocol: low / standard / high / super
/// - extended plugins (e.g. the hebijunge subscription): 128k, 192k, 320k,
///   flac, flac24bit, hires, atmos, master, ...
///
/// The official identifiers map onto the four tiers one to one:
/// low -> 128k, standard -> 320k, high -> flac, super -> flac24bit/hires.
/// Extended identifiers collapse into the same tiers; within a tier the
/// highest declared identifier is requested first.
enum MusicFreeQualityMapper {
    static func normalizedQualityKey(_ raw: String) -> String {
        var value = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        value = value.replacingOccurrences(of: " ", with: "")
        value = value.replacingOccurrences(of: "_", with: "")
        value = value.replacingOccurrences(of: "-", with: "")
        if value.hasSuffix("kbps") {
            value.removeLast(4)
        } else if value.hasSuffix("bps") {
            value.removeLast(3)
        }
        if value.hasPrefix("mp3") {
            let stripped = String(value.dropFirst(3))
            if audioQuality(forNormalizedKey: stripped) != nil {
                value = stripped
            }
        }
        switch value {
        case "flac24", "24bit", "flac24bitlossless", "hireslossless", "hireslosslessaudio":
            return "flac24bit"
        default:
            return value
        }
    }

    private static func audioQuality(forNormalizedKey key: String) -> AudioQuality? {
        switch key {
        case "low", "128k", "128", "mgg", "96k", "96", "64k", "64", "aac":
            return .standard
        case "standard", "192k", "192", "320k", "320", "higher", "exhigh", "hq":
            return .high
        case "high", "lossless", "flac", "sq", "ape":
            return .lossless
        case "super", "hires", "flac24bit", "master", "atmos", "atmosplus", "dolby", "vinyl":
            return .hiRes
        default:
            return nil
        }
    }

    static func audioQuality(for raw: String) -> AudioQuality? {
        audioQuality(forNormalizedKey: normalizedQualityKey(raw))
    }

    static func audioQualities(for rawValues: [String]) -> [AudioQuality] {
        var found: Set<AudioQuality> = []
        for raw in rawValues {
            if let quality = audioQuality(for: raw) { found.insert(quality) }
        }
        return AudioQuality.allCases.filter { found.contains($0) }
    }

    /// The plugin-facing quality value used by an official-protocol plugin.
    static func officialQuality(for quality: AudioQuality) -> String {
        switch quality {
        case .standard: return "low"
        case .high: return "standard"
        case .lossless: return "high"
        case .hiRes: return "super"
        }
    }

    private static func qualityRank(forNormalizedKey key: String) -> Int {
        switch key {
        case "master": return 160
        case "atmosplus": return 155
        case "hires": return 150
        case "super": return 145
        case "flac24bit": return 140
        case "atmos": return 130
        case "dolby": return 125
        case "vinyl": return 120
        case "flac": return 100
        case "sq": return 99
        case "ape": return 98
        case "lossless": return 95
        case "high": return 90
        case "320k": return 85
        case "higher": return 84
        case "exhigh": return 83
        case "hq": return 82
        case "standard": return 80
        case "192k": return 75
        case "128k": return 70
        case "low": return 65
        case "mgg": return 60
        case "96k": return 55
        case "64k": return 50
        case "aac": return 45
        default: return 0
        }
    }

    /// Raw quality identifiers to pass to `getMediaSource(musicItem, quality)`
    /// for the requested tier, best/most-capable first. Returns an empty array
    /// when the plugin explicitly declares qualities but none in this tier.
    static func preferredRawQualities(for quality: AudioQuality, available: [String]) -> [String] {
        var seen: Set<String> = []
        var matches: [(raw: String, rank: Int, index: Int)] = []
        for (index, raw) in available.enumerated() {
            let normalized = normalizedQualityKey(raw)
            guard audioQuality(forNormalizedKey: normalized) == quality,
                  seen.insert(normalized).inserted else { continue }
            matches.append((raw, qualityRank(forNormalizedKey: normalized), index))
        }
        return matches.sorted { left, right in
            if left.rank != right.rank { return left.rank > right.rank }
            return left.index < right.index
        }.map { $0.raw }
    }

    static func hasRecognizedQuality(_ available: [String]) -> Bool {
        available.contains { audioQuality(for: $0) != nil }
    }

    /// Candidate qualities advertised for search results and the source picker.
    static func availableQualities(itemQualityKeys: [String], pluginQualitys: [String]) -> [AudioQuality] {
        var found: Set<AudioQuality> = []

        func collect(_ keys: [String]) {
            for raw in keys {
                if let quality = audioQuality(for: raw) { found.insert(quality) }
            }
        }

        if !itemQualityKeys.isEmpty {
            collect(itemQualityKeys)
            if found.isEmpty { collect(pluginQualitys) }
        } else {
            collect(pluginQualitys)
        }
        if found.isEmpty { return AudioQuality.allCases }
        return AudioQuality.allCases.filter { found.contains($0) }
    }

    /// Quality identifiers embedded in one search item:
    /// `qualities` (object or array), `source` (object), `qualitys` (array)
    /// and `quality` (string).
    static func itemQualityKeys(from item: [String: Any]) -> [String] {
        var keys: [String] = []
        var seen: Set<String> = []
        func append(_ value: String) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { return }
            keys.append(trimmed)
        }
        if let dictionary = item["qualities"] as? [String: Any] {
            dictionary.keys.forEach(append)
        } else if let array = item["qualities"] as? [Any] {
            array.compactMap { $0 as? String }.forEach(append)
        }
        if let dictionary = item["source"] as? [String: Any] {
            dictionary.keys.forEach(append)
        }
        if let array = item["qualitys"] as? [Any] {
            array.compactMap { $0 as? String }.forEach(append)
        }
        if let value = item["quality"] as? String {
            append(value)
        }
        return keys
    }

    static func itemQualityKeys(fromItemJSON json: String) -> [String] {
        guard let data = json.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              let dictionary = value as? [String: Any] else {
            return []
        }
        return itemQualityKeys(from: dictionary)
    }
}

// MARK: - Errors

enum MusicFreeImportError: LocalizedError {
    case invalidURL
    case downloadFailed(String)
    case tooLarge
    case invalidText
    case emptyScript
    case looksLikeSubscription
    case looksLikeHTML
    case invalidSubscription(String)
    case missingPlatform
    case reservedPlatform(String)
    case noPluginMethods
    case invalidFile(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return String(localized: "请输入有效的 http 或 https 链接")
        case .downloadFailed(let message):
            return String(localized: "下载插件失败：\(message)")
        case .tooLarge:
            return String(localized: "插件脚本过大（最多 4 MB）")
        case .invalidText:
            return String(localized: "插件脚本不是有效的 UTF-8 文本")
        case .emptyScript:
            return String(localized: "插件脚本内容为空")
        case .looksLikeSubscription:
            return String(localized: "这看起来是 MusicFree 订阅文件（JSON），请使用「导入 MusicFree 订阅」。")
        case .looksLikeHTML:
            return String(localized: "下载到的内容是 HTML 页面，而不是插件脚本（可能被代理或网络拦截）。")
        case .invalidSubscription(let message):
            return message
        case .missingPlatform:
            return String(localized: "插件缺少 platform 字段，不是有效的 MusicFree 插件。")
        case .reservedPlatform(let name):
            return String(localized: "插件名「\(name)」为 MusicFree 保留名称，不能安装。")
        case .noPluginMethods:
            return String(localized: "插件没有导出任何可调用的方法。")
        case .invalidFile(let message):
            return message
        }
    }
}

enum MusicFreeSourceError: LocalizedError {
    case notFound
    case missingRemoteURL
    case unavailable(String)
    case disabled(String)
    case notReady(String, String?)
    case invalidItem
    case qualityUnavailable(String, AudioQuality)
    case noMediaSource(String)
    case playbackFailed(String, String)
    case variableUpdateFailed(String, String)

    var errorDescription: String? {
        switch self {
        case .notFound:
            return String(localized: "未找到该 MusicFree 音源")
        case .missingRemoteURL:
            return String(localized: "该插件没有记录可用的远程地址，无法从网络刷新。")
        case .unavailable(let name):
            return String(localized: "MusicFree 音源「\(name)」已不可用。")
        case .disabled(let name):
            return String(localized: "MusicFree 音源「\(name)」已停用，请先在「音源」中启用。")
        case .notReady(let name, let message):
            if let message, !message.isEmpty {
                return String(localized: "MusicFree 音源「\(name)」尚未就绪：\(message)")
            }
            return String(localized: "MusicFree 音源「\(name)」尚未就绪。")
        case .invalidItem:
            return String(localized: "这首歌曲缺少 MusicFree 所需的媒体信息，请重新搜索。")
        case .qualityUnavailable(let name, let quality):
            return String(localized: "MusicFree 音源「\(name)」不提供 \(quality.title)。")
        case .noMediaSource(let name):
            return String(localized: "MusicFree 音源「\(name)」没有返回可用的播放地址。")
        case .playbackFailed(let name, let reason):
            return String(localized: "MusicFree 音源「\(name)」解析播放地址失败：\(reason)")
        case .variableUpdateFailed(let name, let message):
            if message.isEmpty {
                return String(localized: "MusicFree 音源「\(name)」应用用户变量后初始化失败。")
            }
            return String(localized: "MusicFree 音源「\(name)」应用用户变量后初始化失败：\(message)")
        }
    }
}
