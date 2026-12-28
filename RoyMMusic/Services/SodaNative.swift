import Foundation

/// Errors surfaced by the native Soda fallback. Network failures are left as
/// `URLError` so the shared health heuristics can classify them as transient.
enum SodaNativeError: LocalizedError, Sendable {
    case invalidURL
    case badStatus(Int)
    case invalidPayload
    case service(String)
    case missingTrackID
    case missingPlayableURL

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return String(localized: "无法生成汽水音乐地址")
        case .badStatus(let code):
            return String(localized: "汽水音乐返回 HTTP \(code)")
        case .invalidPayload:
            return String(localized: "汽水音乐返回了无法解析的数据")
        case .service(let message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty
                ? String(localized: "汽水音乐返回了无法解析的数据")
                : trimmed
        case .missingTrackID:
            return String(localized: "这首歌缺少汽水音乐歌曲 ID")
        case .missingPlayableURL:
            return String(localized: "汽水音乐没有返回可用的播放地址")
        }
    }
}

/// Native Soda (汽水音乐) fallback for MusicFree plugins that declare the qishui
/// platform.
///
/// Some upstream qishui MusicFree plugins currently initialize, but their
/// search/getMediaSource/getLyric paths return nothing. The fallback uses the
/// same public endpoints as the reference qishui plugin:
///
/// - Search: `GET https://api-vehicle.volcengine.com/v2/search/type`
/// - Stream: `GET https://beta-luna.douyin.com/luna/h5/seo_track`, then the
///   GetPlayInfo URL (`track_player.url_player_info`) or `video_model`
/// - Lyrics: `GET https://api-vehicle.volcengine.com/v2/custom/contents`
///
/// The manager still calls the plugin first. This helper only runs for plugins
/// whose declared platform or name indicates Soda, and only after the plugin
/// returned nothing or failed.
enum SodaNative {
    struct SearchItem: Sendable {
        let id: String
        let title: String
        let artist: String
        let album: String
        let duration: TimeInterval?
        let artwork: String?
    }

    struct ResolvedStream: Sendable {
        let url: URL
        let quality: AudioQuality
        let headers: [String: String]
    }

    struct Lyrics: Sendable {
        let lrc: String
        let translation: String?
    }

    /// Quality keys advertised for native-search items. Soda's public stream
    /// is AAC; the usual ladder tops out below 320 kbps, so the four-tier
    /// mapping stops at `.high` and never claims lossless.
    static let supportedQualityKeys = ["128k", "320k"]

    // MARK: - Eligibility

    /// Conservative qishui detection. A subscription title alone never opts an
    /// unrelated plugin in; the plugin's own platform or name must indicate
    /// Soda. The visible display name is only consulted when the plugin did not
    /// declare its own name.
    static func isEligible(_ record: MusicFreeSourceRecord) -> Bool {
        if platformIndicatesQishui(record.metadata.platform) { return true }
        if nameIndicatesQishui(record.metadata.name) { return true }
        let ownName = record.metadata.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if ownName.isEmpty, nameIndicatesQishui(record.displayName) { return true }
        return false
    }

    private static let qishuiPlatformKeys: Set<String> = [
        "qishui", "qs", "soda", "汽水", "汽水音乐", "qishuimusic"
    ]

    private static func platformIndicatesQishui(_ raw: String) -> Bool {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !value.isEmpty else { return false }
        if qishuiPlatformKeys.contains(value) { return true }
        if value.contains("汽水") || value.contains("qishui") || value.contains("soda") {
            return true
        }
        let tokens = value
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
        return tokens.contains("qishui") || tokens.contains("soda") || tokens.contains("qs")
    }

    private static func nameIndicatesQishui(_ raw: String) -> Bool {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !value.isEmpty else { return false }
        if value.contains("汽水") || value.contains("qishui") || value.contains("soda") {
            return true
        }
        let tokens = value
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
        return tokens.contains("soda")
    }

    // MARK: - Search

    /// Page-based Soda search. Reuses the built-in LX adapter so the MusicFree
    /// fallback and the native platform search share one request/mapping path.
    static func search(
        query: String,
        page: Int,
        limit: Int
    ) async throws -> [SearchItem] {
        try Task.checkCancellation()
        let items = try await LXPlatformSearch.searchQs(
            query: query,
            page: page,
            limit: limit
        )
        try Task.checkCancellation()
        return items.map { item in
            SearchItem(
                id: item.songID,
                title: item.title,
                artist: item.artist,
                album: item.album,
                duration: item.duration,
                artwork: item.coverURL
            )
        }
    }

    // MARK: - Stream

    private static let seoTrackBase = "https://beta-luna.douyin.com/luna/h5/seo_track"
    private static let contentsBase = "https://api-vehicle.volcengine.com/v2/custom/contents"
    private static let chromeUserAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"
    private static let streamHeaders = [
        "User-Agent": chromeUserAgent,
        "Accept": "*/*",
        "Referer": "https://www.douyin.com/"
    ]
    private static let contentsHeaders = [
        "User-Agent": chromeUserAgent,
        "Accept": "application/json, text/plain, */*"
    ]

    /// Resolves a Soda track id to one playable stream. The endpoint offers
    /// several AAC bitrates, but never lossless: `.standard` prefers a
    /// ~128 kbps entry and every higher requested tier prefers the best
    /// available entry. The returned `quality` is the tier actually served, so
    /// a lossless request is never labelled lossless.
    static func resolveStream(
        trackID: String,
        quality: AudioQuality
    ) async throws -> ResolvedStream {
        let id = trackID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { throw SodaNativeError.missingTrackID }
        guard let seoURL = makeURL(seoTrackBase, [
            ("track_id", id),
            ("device_platform", "web")
        ]) else {
            throw SodaNativeError.invalidURL
        }

        try Task.checkCancellation()
        let seo = try await fetchJSON(
            url: seoURL,
            headers: streamHeaders,
            timeout: 15
        )
        guard let trackPlayer = seo["track_player"] as? [String: Any] else {
            let message = JSONTraversal.string(
                JSONTraversal.value(at: "status_info.status_msg", in: seo)
            ) ?? ""
            throw SodaNativeError.service(message)
        }

        var candidates: [StreamCandidate] = []

        // Preferred path: the GetPlayInfo response. It exposes the full bitrate
        // ladder as PlayInfoList, while older shapes return `url`/`video_list`.
        if let rawInfo = trackPlayer["url_player_info"] {
            if let infoString = rawInfo as? String, let infoURL = httpURL(infoString) {
                do {
                    let info = try await fetchJSON(
                        url: infoURL,
                        headers: streamHeaders,
                        timeout: 15
                    )
                    candidates = streamCandidates(from: info)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    if Task.isCancelled { throw CancellationError() }
                    // Fall through to video_model below.
                }
            } else if let info = rawInfo as? [String: Any] {
                candidates = streamCandidates(from: info)
            }
        }

        if candidates.isEmpty, let rawModel = trackPlayer["video_model"] {
            let model = parsedJSONValue(rawModel)
            if let model {
                candidates = streamCandidates(from: model)
            }
        }

        guard let chosen = chooseStream(from: candidates, requested: quality) else {
            throw SodaNativeError.missingPlayableURL
        }
        return ResolvedStream(
            url: chosen.url,
            quality: chosen.quality,
            headers: streamHeaders
        )
    }

    private struct StreamCandidate {
        let url: URL
        let bitrate: Int?
        let label: String?
        let isBackup: Bool
        let order: Int
    }

    private struct ChosenStream {
        let url: URL
        let quality: AudioQuality
    }

    private static func chooseStream(
        from candidates: [StreamCandidate],
        requested: AudioQuality
    ) -> ChosenStream? {
        guard !candidates.isEmpty else { return nil }
        let sorted = candidates.sorted { left, right in
            let leftRank = streamRank(left)
            let rightRank = streamRank(right)
            if leftRank != rightRank { return leftRank < rightRank }
            // Among equal bitrates keep the primary URL last so `last`/`last(where:)`
            // prefers it over the backup.
            if left.isBackup != right.isBackup { return left.isBackup }
            return left.order < right.order
        }
        let chosen: StreamCandidate
        if requested == .standard {
            chosen = sorted.last(where: { candidateQuality($0) == .standard }) ?? sorted[0]
        } else {
            chosen = sorted[sorted.count - 1]
        }
        let actual = candidateQuality(chosen)
            ?? (requested == .standard ? .standard : .high)
        return ChosenStream(url: chosen.url, quality: actual)
    }

    private static func streamRank(_ candidate: StreamCandidate) -> Int {
        if let bitrate = candidate.bitrate, bitrate > 0 { return bitrate }
        switch (candidate.label ?? "").lowercased() {
        case "low": return 64_000
        case "medium": return 96_000
        case "higher": return 128_000
        case "highest", "high": return 256_000
        default: return 0
        }
    }

    private static func candidateQuality(_ candidate: StreamCandidate) -> AudioQuality? {
        if let bitrate = candidate.bitrate, bitrate > 0 {
            return bitrate >= 200_000 ? .high : .standard
        }
        guard let label = candidate.label?.lowercased() else { return nil }
        switch label {
        case "highest", "high", "lossless", "flac": return .high
        case "higher", "medium", "low", "standard": return .standard
        default: return nil
        }
    }

    private static func parsedJSONValue(_ raw: Any) -> Any? {
        guard let string = raw as? String else { return raw }
        guard let data = string.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    /// Walks the GetPlayInfo / video_model shapes for URL-bearing dictionaries.
    /// Handles `url`, `video_list[].main_url/backup_url` and GetPlayInfo's
    /// `Result.Data.PlayInfoList[].MainPlayUrl/BackupPlayUrl`.
    private static func streamCandidates(from root: Any) -> [StreamCandidate] {
        var candidates: [StreamCandidate] = []
        var seen: Set<String> = []
        var order = 0
        let urlKeys = [
            "url", "main_url", "backup_url",
            "MainPlayUrl", "BackupPlayUrl", "mainUrl", "backupUrl"
        ]

        func walk(_ value: Any, depth: Int) {
            guard depth < 8 else { return }
            if let dictionary = value as? [String: Any] {
                let bitrate = streamBitrate(from: dictionary)
                let label = streamLabel(from: dictionary)
                for key in urlKeys {
                    guard let raw = dictionary[key] as? String,
                          let url = httpURL(raw),
                          seen.insert(url.absoluteString).inserted else { continue }
                    candidates.append(
                        StreamCandidate(
                            url: url,
                            bitrate: bitrate,
                            label: label,
                            isBackup: key.lowercased().contains("backup"),
                            order: order
                        )
                    )
                    order += 1
                }
                for (_, child) in dictionary {
                    if child is [String: Any] || child is [Any] {
                        walk(child, depth: depth + 1)
                    }
                }
            } else if let array = value as? [Any] {
                for child in array {
                    if child is [String: Any] || child is [Any] {
                        walk(child, depth: depth + 1)
                    }
                }
            }
        }

        walk(root, depth: 0)
        return candidates
    }

    private static func streamBitrate(from dictionary: [String: Any]) -> Int? {
        for key in ["Bitrate", "bitrate", "BitRate", "bit_rate"] {
            if let value = JSONTraversal.double(dictionary[key]),
               value.isFinite, value > 0 {
                return Int(value)
            }
        }
        return nil
    }

    private static func streamLabel(from dictionary: [String: Any]) -> String? {
        for key in ["Quality", "quality"] {
            if let value = JSONTraversal.string(dictionary[key]), !value.isEmpty {
                return value
            }
        }
        if let gear = JSONTraversal.string(dictionary["gear_des_key"]) {
            // e.g. "0:M4A|1:audio|2:aac|5:higher|10000:105"
            for component in gear.split(separator: "|") {
                let pieces = component.split(separator: ":", maxSplits: 1)
                if pieces.count == 2, pieces[0] == "5", !pieces[1].isEmpty {
                    return String(pieces[1])
                }
            }
        }
        return nil
    }

    // MARK: - Lyrics

    /// Fetches the plain and translated LRC from the contents endpoint. Returns
    /// nil when the track has no timed lyric text (for example instrumentals).
    static func lyrics(trackID: String) async throws -> Lyrics? {
        let id = trackID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { throw SodaNativeError.missingTrackID }
        guard let url = makeURL(contentsBase, [
            ("sources", "qishui"),
            ("need_author", "true"),
            ("need_album", "true"),
            ("need_ugc", "true"),
            ("need_stat", "true"),
            ("item_ids", id)
        ]) else {
            throw SodaNativeError.invalidURL
        }

        try Task.checkCancellation()
        let json = try await fetchJSON(url: url, headers: contentsHeaders, timeout: 12)
        if let errno = JSONTraversal.double(json["errno"]), errno != 0 {
            let message = JSONTraversal.string(json["msg"]) ?? ""
            throw SodaNativeError.service(message)
        }
        guard let data = json["data"] as? [String: Any],
              let list = data["list"] as? [Any],
              let item = list.first as? [String: Any] else {
            return nil
        }
        let lrc = JSONTraversal.string(
            JSONTraversal.value(at: "lyric_info.lyric_text", in: item)
        )?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !lrc.isEmpty else { return nil }
        let translation = JSONTraversal.string(
            JSONTraversal.value(at: "tlyric_info.lyric_text", in: item)
        )?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Lyrics(
            lrc: lrc,
            translation: (translation?.isEmpty == false) ? translation : nil
        )
    }

    // MARK: - HTTP helpers

    private static func makeURL(_ base: String, _ query: [(String, String)]) -> URL? {
        var components = URLComponents(string: base)
        components?.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        return components?.url
    }

    private static func httpURL(_ raw: String?) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            return nil
        }
        return url
    }

    /// Performs a GET and validates both the HTTP status and the JSON object.
    /// `URLError`s propagate so `SourceProbeHeuristics` can classify timeouts
    /// and offline states as transient; cancellation is normalized to
    /// `CancellationError`.
    private static func fetchJSON(
        url: URL,
        headers: [String: String],
        timeout: TimeInterval
    ) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        let result: (Data, URLResponse)
        do {
            result = try await URLSession.shared.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }
        try Task.checkCancellation()
        let data = result.0
        let response = result.1

        guard let http = response as? HTTPURLResponse else {
            throw SodaNativeError.invalidPayload
        }
        guard (200..<300).contains(http.statusCode) else {
            throw SodaNativeError.badStatus(http.statusCode)
        }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw SodaNativeError.invalidPayload
        }
        guard let dictionary = object as? [String: Any] else {
            throw SodaNativeError.invalidPayload
        }
        return dictionary
    }
}
