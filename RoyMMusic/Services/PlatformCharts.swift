import Foundation
import CommonCrypto

enum PlatformChartError: LocalizedError {
    case unsupportedBoard
    case invalidURL
    case badStatus(Int)
    case invalidPayload(String)
    case service(String)
    case empty

    var errorDescription: String? {
        switch self {
        case .unsupportedBoard:
            return String(localized: "该榜单没有可用的官方接口")
        case .invalidURL:
            return String(localized: "无法生成榜单请求地址")
        case .badStatus(let code):
            return String(localized: "榜单接口返回 HTTP \(code)")
        case .invalidPayload(let message):
            return message
        case .service(let message):
            return message
        case .empty:
            return String(localized: "榜单接口暂时没有返回歌曲")
        }
    }
}

/// Official platform chart fetching and parsing.
///
/// The board identifiers live in `ChartSource.boards()` (`ChartModels.swift`).
/// Endpoints below were verified live on 2026-12-21 and mirror the public
/// adapters used by LX Music where possible, including the `musicInfo` payload
/// shapes the app already produces for LX custom sources.
///
/// Platform endpoints and response shapes:
///
/// - 酷我: `https://wbd.kuwo.cn/api/bd/bang/bang_info`
///   Query: URL-encoded AES-128-ECB `data` + `time` + `appId` + `sign`
///   (MD5 of appId + data + time). The response body is URL-encoded base64 of
///   AES-128-ECB encrypted JSON. Decrypted shape:
///   `{ code: 200, data: { name, musiclist: [{ id, name, artist, album,
///   albumId, pic, duration, n_minfo }] } }`.
///   Fallback (no cover / no quality metadata):
///   `https://kbangserver.kuwo.cn/ksong.s?from=pc&fmt=json&pn=0&rn=100&type=bang&data=content&id=16&show_copyright_off=0&pcmp4=1&isbang=1`
///   with `{ name, musiclist: [{ id, name, artist, album, albumid,
///   song_duration, formats }] }`.
///
/// - 酷狗: `http://mobilecdnbj.kugou.com/api/v3/rank/song`
///   Query: `version=9108&ranktype=1&plat=0&pagesize=100&area_code=1&page=1&rankid=8888&with_res_tag=0&show_portrait_mv=0`
///   (the HTTPS host currently has a certificate mismatch, so HTTP is used and
///   the app's ATS setting permits it). Shape: `{ errcode: 0, status: 1,
///   data: { total, info: [{ songname, authors, audio_id, hash, album_id,
///   remark, duration, filesize, 320filesize, sqfilesize, filesize_high,
///   trans_param.union_cover }] } }`.
///   Fallback: `https://m.kugou.com/rank/info/?rankid=8888&page=1&json=true`
///   with `{ info: { rankname }, songs: { list: [ ... same fields ... ] } }`.
///
/// - QQ音乐: POST `https://u.y.qq.com/cgi-bin/musicu.fcg`
///   Body: `{ toplist: { module: "musicToplist.ToplistInfoServer",
///   method: "GetDetail", param: { topid: 26, num: 100, period: "" } },
///   comm: { uin: 0, format: "json", ct: 20, cv: 1859 } }`.
///   Shape: `{ code: 0, toplist: { code: 0, data: { data: { title },
///   songInfoList: [{ id, mid, title, singer, album, interval,
///   file: { media_mid, size_128mp3, size_320mp3, size_flac, size_hires } }] } } }`.
///
/// - 网易云音乐: POST `https://music.163.com/weapi/v6/playlist/detail`
///   with weapi-encrypted `{ id: "3778678", n: 100, s: 8, csrf_token: "" }`.
///   Shape: `{ code: 200, playlist: { name, tracks: [{ id, name, ar, al,
///   dt, h, m, l, sq, hr }] } }`.
///   Fallback: `https://music.163.com/api/playlist/detail?id=3778678`
///   with `{ result: { name, tracks: [{ id, name, artists, album,
///   duration, hMusic, lMusic, sqMusic, hrMusic }] } }`.
///
/// - 咪咕音乐: `https://app.c.nf.migu.cn/MIGUM2.0/v1.0/content/querycontentbyId.do?columnId=27186466&needAll=0`
///   Shape: `{ code: "000000", columnInfo: { columnTitle, contents: [{
///   objectInfo: { songId, copyrightId, songName, singer, album, albumId,
///   albumImgs, newRateFormats, rateFormats, length, lrcUrl, mrcUrl, trcUrl } }] } }`.
///
/// - 汽水音乐: GET `https://api5-lf.qishui.com/luna/charts/{id}?charge=0`
///   with the music app's `com.luna.music` user agent, `X-Argus: =`, and
///   `x-common-params-v2: channel=appstore&aid=8478&device_id=1100210274091033`.
///   Shape: `{ chart: { title, track_ranks: [{ track: { id, name,
///   artists: [{ name }], album: { id, name, url_cover }, duration } }] } }`.
///   `duration` is milliseconds. Covers combine `album.url_cover.uri` with
///   `urls[0]` and `template_prefix` as
///   `{urls[0]}{uri}~{template_prefix}-resize:960:960.png`.
enum PlatformCharts {
    // MARK: - Public API

    /// Fetches and parses one official chart. Only boards backed by a real
    /// platform endpoint are accepted; aggregate-fallback boards are handled by
    /// `ChartStore` from the built-in search instead.
    static func officialChart(
        source: ChartSource,
        category: ChartCategory,
        limit: Int = 100
    ) async throws -> ChartResult {
        try Task.checkCancellation()
        let board = source.board(for: category)
        guard !board.usesAggregate, let boardID = board.boardID else {
            throw PlatformChartError.unsupportedBoard
        }
        let count = max(1, min(limit, 100))
        let fetched: FetchedChart
        switch source {
        case .kuwo:
            fetched = try await fetchKuwo(boardID: boardID, limit: count)
        case .kugou:
            fetched = try await fetchKugou(boardID: boardID, limit: count)
        case .qq:
            fetched = try await fetchQQ(boardID: boardID, limit: count)
        case .netease:
            fetched = try await fetchNetEase(playlistID: boardID, limit: count)
        case .migu:
            fetched = try await fetchMigu(columnID: boardID, limit: count)
        case .soda:
            fetched = try await fetchSoda(boardID: boardID, limit: count)
        case .aggregate:
            throw PlatformChartError.unsupportedBoard
        }
        try Task.checkCancellation()
        guard !fetched.tracks.isEmpty else {
            throw PlatformChartError.empty
        }
        let responseTitle = fetched.title?.lxTrimmed
        let chartTitle = (responseTitle?.isEmpty == false) ? responseTitle : board.officialTitle
        return ChartResult(
            source: source,
            category: category,
            entries: makeEntries(from: fetched.tracks),
            chartTitle: chartTitle,
            note: nil,
            isFallback: false,
            updatedAt: Date()
        )
    }

    // MARK: - Kuwo

    private static let kuwoWBDKey = Data([
        112, 87, 39, 61, 199, 250, 41, 191, 57, 68, 45, 114, 221, 94, 140, 228
    ])
    private static let kuwoAppID = "y67sprxhhpws"
    private static let kuwoCarSource = "kwplayercar_ar_6.0.1.0_apk_keluze.apk"

    private static func fetchKuwo(boardID: String, limit: Int) async throws -> FetchedChart {
        do {
            return try await fetchKuwoWBD(boardID: boardID, limit: limit)
        } catch {
            if Task.isCancelled || error is CancellationError {
                throw CancellationError()
            }
            return try await fetchKuwoLegacy(boardID: boardID, limit: limit)
        }
    }

    private static func fetchKuwoWBD(boardID: String, limit: Int) async throws -> FetchedChart {
        let payload: [String: Any] = [
            "uid": "",
            "devId": "",
            "sFrom": "kuwo_sdk",
            "user_type": "AP",
            "carSource": kuwoCarSource,
            "id": boardID,
            "pn": 0,
            "rn": limit
        ]
        let plain = try JSONSerialization.data(withJSONObject: payload, options: [])
        guard let encrypted = aesECB(plain, key: kuwoWBDKey, encrypt: true) else {
            throw PlatformChartError.service(String(localized: "酷我榜单请求加密失败"))
        }
        let dataString = encrypted.base64EncodedString()
        let time = String(Int(Date().timeIntervalSince1970 * 1000))
        let sign = LXCrypto.md5Hex(kuwoAppID + dataString + time).uppercased()
        // Build the query by hand: URLComponents may leave `+` unescaped, which
        // some query parsers turn into a space and break the base64 payload.
        let query = "data=\(formEncode(dataString))&time=\(formEncode(time))"
            + "&appId=\(formEncode(kuwoAppID))&sign=\(formEncode(sign))"
        guard let url = URL(string: "https://wbd.kuwo.cn/api/bd/bang/bang_info?\(query)") else {
            throw PlatformChartError.invalidURL
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let responseData = try await performData(request)
        try Task.checkCancellation()
        guard let rawString = String(data: responseData, encoding: .utf8) else {
            throw PlatformChartError.invalidPayload(String(localized: "酷我榜单没有返回数据"))
        }
        let rawText = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawText.isEmpty else {
            throw PlatformChartError.invalidPayload(String(localized: "酷我榜单没有返回数据"))
        }
        if rawText.hasPrefix("{") {
            let object = (try? JSONSerialization.jsonObject(with: Data(rawText.utf8))) as? [String: Any]
            throw PlatformChartError.service(string(object?["msg"]) ?? String(localized: "酷我榜单请求失败"))
        }
        let encoded = rawText.removingPercentEncoding ?? rawText
        guard let encryptedResponse = Data(
            base64Encoded: encoded,
            options: .ignoreUnknownCharacters
        ),
            let decrypted = aesECB(encryptedResponse, key: kuwoWBDKey, encrypt: false) else {
            throw PlatformChartError.invalidPayload(String(localized: "酷我榜单响应无法解析"))
        }
        let decodedObject = try? JSONSerialization.jsonObject(with: decrypted)
        guard let json = decodedObject as? [String: Any] else {
            throw PlatformChartError.invalidPayload(String(localized: "酷我榜单响应无法解析"))
        }
        guard int(json["code"]) == 200, let data = json["data"] as? [String: Any] else {
            throw PlatformChartError.service(string(json["msg"]) ?? String(localized: "酷我榜单服务暂不可用"))
        }
        let rawItems = (data["musiclist"] as? [Any]) ?? []
        var tracks: [Track] = []
        for raw in rawItems {
            guard tracks.count < limit, let item = raw as? [String: Any] else { continue }
            guard let songID = nonEmpty(string(item["id"])) else { continue }
            let title = decodeHTML(string(item["name"]) ?? "")
            guard !title.isEmpty else { continue }
            let artist = decodeHTML(string(item["artist"]) ?? "")
                .replacingOccurrences(of: "&", with: "、")
            let album = decodeHTML(string(item["album"]) ?? "")
            let albumID = string(item["albumId"]) ?? ""
            let duration = positiveDuration(double(item["duration"]))
            let cover = nonEmpty(string(item["pic"])) ?? nonEmpty(string(item["pic300"]))
            let qualities = kuwoQualities(
                string(item["n_minfo"]) ?? string(item["nMinfo"]) ?? ""
            )
            let (types, typeMap) = qualityPayloads(qualities)
            var info: [String: Any] = [
                "name": title,
                "singer": artist.isEmpty ? String(localized: "未知艺人") : artist,
                "albumName": album,
                "albumId": albumID,
                "source": LXPlatform.kw.rawValue,
                "interval": formatPlayTime(duration),
                "songmid": songID,
                "musicrid": "MUSIC_\(songID)",
                "img": imageValue(cover),
                "lrc": NSNull(),
                "types": types,
                "_types": typeMap,
                "typeUrl": [:]
            ]
            if let duration {
                info["_interval"] = duration
            }
            guard let track = makeTrack(
                platform: .kw,
                songID: songID,
                title: title,
                artist: artist,
                album: album,
                duration: duration,
                coverURL: cover,
                musicInfo: info
            ) else { continue }
            tracks.append(track)
        }
        return FetchedChart(title: string(data["name"]), tracks: tracks)
    }

    private static func fetchKuwoLegacy(boardID: String, limit: Int) async throws -> FetchedChart {
        let query = [
            ("from", "pc"),
            ("fmt", "json"),
            ("pn", "0"),
            ("rn", "\(limit)"),
            ("type", "bang"),
            ("data", "content"),
            ("id", boardID),
            ("show_copyright_off", "0"),
            ("pcmp4", "1"),
            ("isbang", "1")
        ]
        guard let url = makeURL("https://kbangserver.kuwo.cn/ksong.s", query) else {
            throw PlatformChartError.invalidURL
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let json = try await performJSON(request)
        try Task.checkCancellation()
        let rawItems = (json["musiclist"] as? [Any]) ?? []
        var tracks: [Track] = []
        for raw in rawItems {
            guard tracks.count < limit, let item = raw as? [String: Any] else { continue }
            guard let songID = nonEmpty(string(item["id"])) else { continue }
            let title = decodeHTML(string(item["name"]) ?? "")
            guard !title.isEmpty else { continue }
            let artist = decodeHTML(string(item["artist"]) ?? "")
                .replacingOccurrences(of: "&", with: "、")
            let album = decodeHTML(string(item["album"]) ?? "")
            let albumID = string(item["albumid"]) ?? ""
            let duration = positiveDuration(double(item["song_duration"]))
            let qualities = kuwoLegacyQualities(string(item["formats"]) ?? "")
            let (types, typeMap) = qualityPayloads(qualities)
            var info: [String: Any] = [
                "name": title,
                "singer": artist.isEmpty ? String(localized: "未知艺人") : artist,
                "albumName": album,
                "albumId": albumID,
                "source": LXPlatform.kw.rawValue,
                "interval": formatPlayTime(duration),
                "songmid": songID,
                "musicrid": "MUSIC_\(songID)",
                "img": NSNull(),
                "lrc": NSNull(),
                "types": types,
                "_types": typeMap,
                "typeUrl": [:]
            ]
            if let duration {
                info["_interval"] = duration
            }
            guard let track = makeTrack(
                platform: .kw,
                songID: songID,
                title: title,
                artist: artist,
                album: album,
                duration: duration,
                coverURL: nil,
                musicInfo: info
            ) else { continue }
            tracks.append(track)
        }
        return FetchedChart(title: string(json["name"]), tracks: tracks)
    }

    private static func kuwoQualities(_ raw: String) -> [ChartQualityEntry] {
        guard !raw.isEmpty else { return [] }
        let regex = try? NSRegularExpression(
            pattern: "level:([^,;]+),bitrate:([0-9]+),format:([^,;]+),size:([^,;]+)"
        )
        var entries: [ChartQualityEntry] = []
        var seen: Set<String> = []
        let range = NSRange(raw.startIndex..<raw.endIndex, in: raw)
        regex?.enumerateMatches(in: raw, options: [], range: range) { match, _, _ in
            guard let match, let fullRange = Range(match.range, in: raw) else { return }
            let parts = raw[fullRange].split(separator: ",")
            guard parts.count >= 4 else { return }
            let bitrate = String(parts[1].split(separator: ":").last ?? "")
            let size = String(parts[3].split(separator: ":").last ?? "")
            let quality: AudioQuality?
            switch bitrate {
            case "4000":
                quality = .hiRes
            case "2000":
                quality = .lossless
            case "320":
                quality = .high
            case "128":
                quality = .standard
            default:
                quality = nil
            }
            guard let quality, seen.insert(quality.rawValue).inserted else { return }
            entries.append(ChartQualityEntry(quality: quality, size: size, hash: nil))
        }
        return entries.sorted { $0.quality < $1.quality }
    }

    private static func kuwoLegacyQualities(_ raw: String) -> [ChartQualityEntry] {
        guard !raw.isEmpty else { return [] }
        let formats = Set(raw.split(separator: "|").map(String.init))
        var entries: [ChartQualityEntry] = []
        if formats.contains("HIRES") || formats.contains("FLAC24") || formats.contains("ALFLAC24") {
            entries.append(ChartQualityEntry(quality: .hiRes, size: nil, hash: nil))
        }
        if formats.contains("ALFLAC") || formats.contains("FLAC") {
            entries.append(ChartQualityEntry(quality: .lossless, size: nil, hash: nil))
        }
        if formats.contains("MP3H") {
            entries.append(ChartQualityEntry(quality: .high, size: nil, hash: nil))
        }
        if formats.contains("MP3128") {
            entries.append(ChartQualityEntry(quality: .standard, size: nil, hash: nil))
        }
        return entries
    }

    /// Kuwo's WBD API encrypts both the query string and the response body with
    /// AES-128-ECB and PKCS#7 padding.
    private static func aesECB(_ input: Data, key: Data, encrypt: Bool) -> Data? {
        guard !input.isEmpty, !key.isEmpty else { return nil }
        let operation: CCOperation = encrypt ? CCOperation(kCCEncrypt) : CCOperation(kCCDecrypt)
        var options = CCOptions(kCCOptionECBMode)
        options |= CCOptions(kCCOptionPKCS7Padding)
        var output = [UInt8](repeating: 0, count: input.count + kCCBlockSizeAES128)
        var outputLength: size_t = 0
        let status = key.withUnsafeBytes { keyBytes in
            input.withUnsafeBytes { inputBytes in
                CCCrypt(
                    operation,
                    CCAlgorithm(kCCAlgorithmAES),
                    options,
                    keyBytes.baseAddress,
                    key.count,
                    nil,
                    inputBytes.baseAddress,
                    input.count,
                    &output,
                    output.count,
                    &outputLength
                )
            }
        }
        guard status == kCCSuccess else { return nil }
        return Data(output.prefix(outputLength))
    }

    // MARK: - Kugou

    private static func fetchKugou(boardID: String, limit: Int) async throws -> FetchedChart {
        do {
            let primary = try await fetchKugouMobile(boardID: boardID, limit: limit)
            if !primary.tracks.isEmpty { return primary }
        } catch {
            if Task.isCancelled || error is CancellationError {
                throw CancellationError()
            }
        }
        return try await fetchKugouMobilePages(boardID: boardID, limit: limit)
    }

    private static func fetchKugouMobile(boardID: String, limit: Int) async throws -> FetchedChart {
        let query = [
            ("version", "9108"),
            ("ranktype", "1"),
            ("plat", "0"),
            ("pagesize", "\(limit)"),
            ("area_code", "1"),
            ("page", "1"),
            ("rankid", boardID),
            ("with_res_tag", "0"),
            ("show_portrait_mv", "0")
        ]
        guard let url = makeURL("http://mobilecdnbj.kugou.com/api/v3/rank/song", query) else {
            throw PlatformChartError.invalidURL
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let json = try await performJSON(request)
        try Task.checkCancellation()
        guard int(json["errcode"]) == 0,
              int(json["status"]) == 1,
              let data = json["data"] as? [String: Any] else {
            throw PlatformChartError.service(string(json["error"]) ?? String(localized: "酷狗榜单服务暂不可用"))
        }
        let rawItems = (data["info"] as? [Any]) ?? []
        return FetchedChart(title: nil, tracks: kugouTracks(from: rawItems, limit: limit))
    }

    private static func fetchKugouMobilePages(
        boardID: String,
        limit: Int
    ) async throws -> FetchedChart {
        let pageSize = 30
        let pages = max(1, Int(ceil(Double(limit) / Double(pageSize))))
        var tracks: [Track] = []
        var seenCharts: Set<String> = []
        var title: String?
        for page in 1...pages {
            try Task.checkCancellation()
            let query = [
                ("rankid", boardID),
                ("page", "\(page)"),
                ("json", "true")
            ]
            guard let url = makeURL("https://m.kugou.com/rank/info/", query) else {
                throw PlatformChartError.invalidURL
            }
            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            let json = try await performJSON(request)
            try Task.checkCancellation()
            if title == nil {
                title = string((json["info"] as? [String: Any])?["rankname"])
            }
            let rawItems = ((json["songs"] as? [String: Any])?["list"] as? [Any]) ?? []
            if rawItems.isEmpty { break }
            for track in kugouTracks(from: rawItems, limit: limit) where tracks.count < limit {
                guard let remoteID = track.remoteID, seenCharts.insert(remoteID).inserted else {
                    continue
                }
                tracks.append(track)
            }
            if tracks.count >= limit || rawItems.count < pageSize { break }
        }
        return FetchedChart(title: title, tracks: tracks)
    }

    private static func kugouTracks(from rawItems: [Any], limit: Int) -> [Track] {
        var tracks: [Track] = []
        for raw in rawItems {
            guard tracks.count < limit, let item = raw as? [String: Any] else { continue }
            guard let audioID = nonEmpty(
                string(item["audio_id"]) ?? string(item["album_audio_id"])
            ),
                let hash = nonEmpty(string(item["hash"])) else { continue }
            let title = decodeHTML(string(item["songname"]) ?? "")
            guard !title.isEmpty else { continue }
            let artist = decodeHTML(singerNames(item["authors"]))
            let album = decodeHTML(
                string(item["remark"]) ?? string(item["album_name"]) ?? ""
            )
            let albumID = string(item["album_id"]) ?? ""
            let duration = positiveDuration(double(item["duration"]))

            var qualities: [ChartQualityEntry] = []
            if (double(item["filesize"]) ?? 0) > 0 {
                qualities.append(
                    ChartQualityEntry(
                        quality: .standard,
                        size: formatBytes(double(item["filesize"])),
                        hash: string(item["hash"])
                    )
                )
            }
            if (double(item["320filesize"]) ?? 0) > 0 {
                qualities.append(
                    ChartQualityEntry(
                        quality: .high,
                        size: formatBytes(double(item["320filesize"])),
                        hash: string(item["320hash"])
                    )
                )
            }
            if (double(item["sqfilesize"]) ?? 0) > 0 {
                qualities.append(
                    ChartQualityEntry(
                        quality: .lossless,
                        size: formatBytes(double(item["sqfilesize"])),
                        hash: string(item["sqhash"])
                    )
                )
            }
            if (double(item["filesize_high"]) ?? 0) > 0 {
                qualities.append(
                    ChartQualityEntry(
                        quality: .hiRes,
                        size: formatBytes(double(item["filesize_high"])),
                        hash: string(item["hash_high"])
                    )
                )
            }
            let (types, typeMap) = qualityPayloads(qualities)
            let cover = kugouCover(item)
            var info: [String: Any] = [
                "name": title,
                "singer": artist.isEmpty ? String(localized: "未知艺人") : artist,
                "albumName": album,
                "albumId": albumID,
                "source": LXPlatform.kg.rawValue,
                "interval": formatPlayTime(duration),
                "songmid": audioID,
                "hash": hash.uppercased(),
                "img": imageValue(cover),
                "lrc": NSNull(),
                "types": types,
                "_types": typeMap,
                "typeUrl": [:]
            ]
            if let albumAudioID = nonEmpty(string(item["album_audio_id"])) {
                info["albumAudioId"] = albumAudioID
            }
            if let duration {
                info["_interval"] = duration
            }
            guard let track = makeTrack(
                platform: .kg,
                songID: audioID,
                title: title,
                artist: artist,
                album: album,
                duration: duration,
                coverURL: cover,
                musicInfo: info
            ) else { continue }
            tracks.append(track)
        }
        return tracks
    }

    private static func kugouCover(_ item: [String: Any]) -> String? {
        let raw = nonEmpty(string(JSONTraversal.value(at: "trans_param.union_cover", in: item)))
            ?? nonEmpty(string(item["album_sizable_cover"]))
        guard let raw else { return nil }
        let sized = raw.replacingOccurrences(of: "{size}", with: "400")
        return normalizeCover(sized)
    }

    // MARK: - QQ Music

    private static func fetchQQ(boardID: String, limit: Int) async throws -> FetchedChart {
        guard let topID = Int(boardID) else {
            throw PlatformChartError.invalidPayload(String(localized: "QQ音乐榜单编号无效"))
        }
        let body: [String: Any] = [
            "toplist": [
                "module": "musicToplist.ToplistInfoServer",
                "method": "GetDetail",
                "param": [
                    "topid": topID,
                    "num": limit,
                    "period": ""
                ]
            ],
            "comm": [
                "uin": 0,
                "format": "json",
                "ct": 20,
                "cv": 1859
            ]
        ]
        let bodyData = try JSONSerialization.data(withJSONObject: body, options: [])
        guard let url = URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg") else {
            throw PlatformChartError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = bodyData
        request.timeoutInterval = 20
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let json = try await performJSON(request)
        try Task.checkCancellation()
        guard int(json["code"]) == 0,
              let top = json["toplist"] as? [String: Any],
              int(top["code"]) == 0,
              let data = top["data"] as? [String: Any] else {
            throw PlatformChartError.service(string(json["message"]) ?? String(localized: "QQ音乐榜单服务暂不可用"))
        }
        let metadata = data["data"] as? [String: Any]
        let chartTitle = string(metadata?["title"])
        let rawItems = (data["songInfoList"] as? [Any])
            ?? (metadata?["songInfoList"] as? [Any])
            ?? []
        var tracks: [Track] = []
        for raw in rawItems {
            guard tracks.count < limit, let item = raw as? [String: Any] else { continue }
            guard let file = item["file"] as? [String: Any],
                  let mediaMID = nonEmpty(string(file["media_mid"])) else { continue }
            guard let songID = nonEmpty(string(item["mid"]) ?? mediaMID) else { continue }
            let songTitle = decodeHTML(string(item["title"]) ?? string(item["name"]) ?? "")
            guard !songTitle.isEmpty else { continue }
            let artist = decodeHTML(singerNames(item["singer"]))
            let album = item["album"] as? [String: Any]
            let albumName = decodeHTML(string(album?["name"]) ?? "")
            let albumMID = string(album?["mid"]) ?? ""
            let duration = positiveDuration(double(item["interval"]))

            var qualities: [ChartQualityEntry] = []
            if (double(file["size_128mp3"]) ?? 0) > 0 {
                qualities.append(
                    ChartQualityEntry(
                        quality: .standard,
                        size: formatBytes(double(file["size_128mp3"])),
                        hash: nil
                    )
                )
            }
            if (double(file["size_320mp3"]) ?? 0) > 0 {
                qualities.append(
                    ChartQualityEntry(
                        quality: .high,
                        size: formatBytes(double(file["size_320mp3"])),
                        hash: nil
                    )
                )
            }
            if (double(file["size_flac"]) ?? 0) > 0 {
                qualities.append(
                    ChartQualityEntry(
                        quality: .lossless,
                        size: formatBytes(double(file["size_flac"])),
                        hash: nil
                    )
                )
            }
            if (double(file["size_hires"]) ?? 0) > 0 {
                qualities.append(
                    ChartQualityEntry(
                        quality: .hiRes,
                        size: formatBytes(double(file["size_hires"])),
                        hash: nil
                    )
                )
            }
            let (types, typeMap) = qualityPayloads(qualities)
            let cover = qqCover(albumMID: albumMID, singers: item["singer"])
            var info: [String: Any] = [
                "name": songTitle,
                "singer": artist.isEmpty ? String(localized: "未知艺人") : artist,
                "albumName": albumName,
                "albumId": albumMID,
                "albumMid": albumMID,
                "source": LXPlatform.tx.rawValue,
                "interval": formatPlayTime(duration),
                "songmid": songID,
                "songId": string(item["id"]) ?? "",
                "strMediaMid": mediaMID,
                "img": imageValue(cover),
                "lrc": NSNull(),
                "types": types,
                "_types": typeMap,
                "typeUrl": [:]
            ]
            if let duration {
                info["_interval"] = duration
            }
            guard let track = makeTrack(
                platform: .tx,
                songID: songID,
                title: songTitle,
                artist: artist,
                album: albumName,
                duration: duration,
                coverURL: cover,
                musicInfo: info
            ) else { continue }
            tracks.append(track)
        }
        return FetchedChart(title: chartTitle, tracks: tracks)
    }

    private static func qqCover(albumMID: String, singers: Any?) -> String? {
        if !albumMID.isEmpty, albumMID != "空" {
            return "https://y.gtimg.cn/music/photo_new/T002R500x500M000\(albumMID).jpg"
        }
        if let array = singers as? [Any],
           let first = array.first as? [String: Any],
           let mid = nonEmpty(string(first["mid"])) {
            return "https://y.gtimg.cn/music/photo_new/T001R500x500M000\(mid).jpg"
        }
        return nil
    }

    // MARK: - NetEase

    private static func fetchNetEase(
        playlistID: String,
        limit: Int
    ) async throws -> FetchedChart {
        do {
            let primary = try await fetchNetEaseWeapi(playlistID: playlistID, limit: limit)
            if !primary.tracks.isEmpty { return primary }
        } catch {
            if Task.isCancelled || error is CancellationError {
                throw CancellationError()
            }
        }
        return try await fetchNetEaseLegacy(playlistID: playlistID, limit: limit)
    }

    private static func fetchNetEaseWeapi(
        playlistID: String,
        limit: Int
    ) async throws -> FetchedChart {
        let payload: [String: Any] = [
            "id": playlistID,
            "n": limit,
            "s": 8,
            "csrf_token": ""
        ]
        let encrypted = try weapi(payload)
        guard let url = URL(string: "https://music.163.com/weapi/v6/playlist/detail") else {
            throw PlatformChartError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue(
            "application/x-www-form-urlencoded",
            forHTTPHeaderField: "Content-Type"
        )
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        request.httpBody = Data(
            "params=\(formEncode(encrypted.params))&encSecKey=\(formEncode(encrypted.encSecKey))".utf8
        )
        let json = try await performJSON(request)
        try Task.checkCancellation()
        guard int(json["code"]) == 200,
              let playlist = json["playlist"] as? [String: Any] else {
            throw PlatformChartError.service(string(json["message"]) ?? String(localized: "网易云音乐榜单服务暂不可用"))
        }
        let rawItems = (playlist["tracks"] as? [Any]) ?? []
        return FetchedChart(
            title: string(playlist["name"]),
            tracks: neteaseTracks(from: rawItems, limit: limit)
        )
    }

    private static func fetchNetEaseLegacy(
        playlistID: String,
        limit: Int
    ) async throws -> FetchedChart {
        guard let url = makeURL(
            "https://music.163.com/api/playlist/detail",
            [("id", playlistID)]
        ) else {
            throw PlatformChartError.invalidURL
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        let json = try await performJSON(request)
        try Task.checkCancellation()
        guard int(json["code"]) == 200,
              let result = json["result"] as? [String: Any] else {
            throw PlatformChartError.service(string(json["message"]) ?? String(localized: "网易云音乐榜单服务暂不可用"))
        }
        let rawItems = (result["tracks"] as? [Any]) ?? []
        return FetchedChart(
            title: string(result["name"]),
            tracks: neteaseTracks(from: rawItems, limit: limit)
        )
    }

    private static func neteaseTracks(from rawItems: [Any], limit: Int) -> [Track] {
        var tracks: [Track] = []
        for raw in rawItems {
            guard tracks.count < limit,
                  let item = raw as? [String: Any],
                  let track = neteaseTrack(from: item) else { continue }
            tracks.append(track)
        }
        return tracks
    }

    private static func neteaseTrack(from item: [String: Any]) -> Track? {
        guard let songID = nonEmpty(string(item["id"])) else { return nil }
        let title = decodeHTML(string(item["name"]) ?? "")
        guard !title.isEmpty else { return nil }
        let artists = (item["artists"] as? [Any]) ?? (item["ar"] as? [Any])
        let artist = decodeHTML(singerNames(artists))
        let album = (item["album"] as? [String: Any]) ?? (item["al"] as? [String: Any])
        let albumName = decodeHTML(string(album?["name"]) ?? "")
        let albumID = string(album?["id"]) ?? ""
        let cover = string(album?["picUrl"])
        let rawDuration = double(item["duration"]) ?? double(item["dt"])
        let duration = positiveDuration(rawDuration.map { $0 / 1000 })
        let privilege = item["privilege"] as? [String: Any]
        let maxBR = int(privilege?["maxbr"]) ?? 0
        let maxLevel = string(privilege?["maxBrLevel"]) ?? ""

        let modernHR = item["hr"] as? [String: Any]
        let modernSQ = item["sq"] as? [String: Any]
        let modernH = item["h"] as? [String: Any]
        let modernL = item["l"] as? [String: Any]
        let modernM = item["m"] as? [String: Any]
        let legacyHR = item["hrMusic"] as? [String: Any]
        let legacySQ = item["sqMusic"] as? [String: Any]
        let legacyH = item["hMusic"] as? [String: Any]
        let legacyL = item["lMusic"] as? [String: Any]
        let legacyM = item["mMusic"] as? [String: Any]

        let hrSize = double(modernHR?["size"]) ?? double(legacyHR?["size"])
        let sqSize = double(modernSQ?["size"]) ?? double(legacySQ?["size"])
        let hSize = double(modernH?["size"]) ?? double(legacyH?["size"])
        let lSize = double(modernL?["size"]) ?? double(legacyL?["size"])
        let mSize = double(modernM?["size"]) ?? double(legacyM?["size"])

        var qualities: [ChartQualityEntry] = []
        if hrSize != nil || maxLevel.lowercased() == "hires" {
            qualities.append(
                ChartQualityEntry(quality: .hiRes, size: formatBytes(hrSize), hash: nil)
            )
        }
        if sqSize != nil || maxBR >= 999_000 {
            qualities.append(
                ChartQualityEntry(quality: .lossless, size: formatBytes(sqSize), hash: nil)
            )
        }
        if hSize != nil || maxBR >= 320_000 {
            qualities.append(
                ChartQualityEntry(quality: .high, size: formatBytes(hSize), hash: nil)
            )
        }
        if lSize != nil || mSize != nil || qualities.isEmpty {
            qualities.append(
                ChartQualityEntry(
                    quality: .standard,
                    size: formatBytes(lSize ?? mSize),
                    hash: nil
                )
            )
        }
        let (types, typeMap) = qualityPayloads(qualities)
        var info: [String: Any] = [
            "name": title,
            "singer": artist.isEmpty ? String(localized: "未知艺人") : artist,
            "albumName": albumName,
            "albumId": albumID,
            "source": LXPlatform.wy.rawValue,
            "interval": formatPlayTime(duration),
            "songmid": item["id"] ?? songID,
            "img": imageValue(normalizeCover(cover)),
            "lrc": NSNull(),
            "types": types,
            "_types": typeMap,
            "typeUrl": [:]
        ]
        if let duration {
            info["_interval"] = duration
        }
        return makeTrack(
            platform: .wy,
            songID: songID,
            title: title,
            artist: artist,
            album: albumName,
            duration: duration,
            coverURL: cover,
            musicInfo: info
        )
    }

    // MARK: - Migu

    private static func fetchMigu(columnID: String, limit: Int) async throws -> FetchedChart {
        let query = [
            ("columnId", columnID),
            ("needAll", "0")
        ]
        guard let url = makeURL(
            "https://app.c.nf.migu.cn/MIGUM2.0/v1.0/content/querycontentbyId.do",
            query
        ) else {
            throw PlatformChartError.invalidURL
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("0146921", forHTTPHeaderField: "channel")
        request.setValue("https://app.c.nf.migu.cn/", forHTTPHeaderField: "Referer")
        let json = try await performJSON(request)
        try Task.checkCancellation()
        guard string(json["code"]) == "000000",
              let column = json["columnInfo"] as? [String: Any] else {
            throw PlatformChartError.service(string(json["info"]) ?? String(localized: "咪咕音乐榜单服务暂不可用"))
        }
        let rawItems = (column["contents"] as? [Any]) ?? []
        var tracks: [Track] = []
        for raw in rawItems {
            guard tracks.count < limit,
                  let content = raw as? [String: Any],
                  let item = content["objectInfo"] as? [String: Any],
                  let track = miguTrack(from: item) else { continue }
            tracks.append(track)
        }
        return FetchedChart(title: string(column["columnTitle"]), tracks: tracks)
    }

    private static func miguTrack(from item: [String: Any]) -> Track? {
        guard let songID = nonEmpty(string(item["songId"])) else { return nil }
        let title = decodeHTML(string(item["songName"]) ?? string(item["name"]) ?? "")
        guard !title.isEmpty else { return nil }
        let artist = decodeHTML(
            string(item["singer"]) ?? singerNames(item["singerList"])
        )
        let album = decodeHTML(string(item["album"]) ?? "")
        let albumID = string(item["albumId"]) ?? ""
        let copyrightID = string(item["copyrightId"]) ?? ""
        let rawDuration = double(item["duration"]) ?? parseClock(string(item["length"]))
        let duration = positiveDuration(rawDuration)
        let cover = miguCover(item)

        let formats = (item["newRateFormats"] as? [Any])
            ?? (item["rateFormats"] as? [Any])
            ?? (item["audioFormats"] as? [Any])
            ?? []
        var qualities: [ChartQualityEntry] = []
        var seenQualities: Set<String> = []
        for raw in formats {
            guard let format = raw as? [String: Any] else { continue }
            let type = (string(format["formatType"]) ?? "").uppercased()
            let quality: AudioQuality?
            switch type {
            case "PQ", "LQ":
                quality = .standard
            case "HQ":
                quality = .high
            case "SQ":
                quality = .lossless
            case "ZQ", "ZQ24", "ZQ24BIT":
                quality = .hiRes
            default:
                quality = nil
            }
            guard let quality, seenQualities.insert(quality.rawValue).inserted else { continue }
            let size = double(format["size"])
                ?? double(format["asize"])
                ?? double(format["iosSize"])
            qualities.append(
                ChartQualityEntry(quality: quality, size: formatBytes(size), hash: nil)
            )
        }
        let (types, typeMap) = qualityPayloads(qualities)
        var info: [String: Any] = [
            "name": title,
            "singer": artist.isEmpty ? String(localized: "未知艺人") : artist,
            "albumName": album,
            "albumId": albumID,
            "source": LXPlatform.mg.rawValue,
            "interval": formatPlayTime(duration),
            "songmid": songID,
            "copyrightId": copyrightID,
            "img": imageValue(normalizeCover(cover)),
            "lrc": NSNull(),
            "types": types,
            "_types": typeMap,
            "typeUrl": [:]
        ]
        if let duration {
            info["_interval"] = duration
        }
        if let lrc = nonEmpty(string(item["lrcUrl"])) {
            info["lrcUrl"] = lrc
        }
        if let mrc = nonEmpty(string(item["mrcUrl"])) {
            info["mrcUrl"] = mrc
        }
        if let trc = nonEmpty(string(item["trcUrl"])) {
            info["trcUrl"] = trc
        }
        return makeTrack(
            platform: .mg,
            songID: songID,
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            coverURL: cover,
            musicInfo: info
        )
    }

    private static func miguCover(_ item: [String: Any]) -> String? {
        if let images = item["albumImgs"] as? [Any] {
            let dictionaries = images.compactMap { $0 as? [String: Any] }
            if let preferred = dictionaries.first(where: {
                string($0["imgSizeType"]) == "03"
            }) {
                if let url = nonEmpty(
                    string(preferred["img"]) ?? string(preferred["webpImg"])
                ) {
                    return url
                }
            }
            for image in dictionaries {
                if let url = nonEmpty(string(image["img"]) ?? string(image["webpImg"])) {
                    return url
                }
            }
        }
        return nonEmpty(
            string(item["img3"]) ?? string(item["img2"]) ?? string(item["img1"])
        )
    }

    // MARK: - Soda Music (汽水音乐)

    private static func fetchSoda(boardID: String, limit: Int) async throws -> FetchedChart {
        guard let url = makeURL(
            "https://api5-lf.qishui.com/luna/charts/\(boardID)",
            [("charge", "0")]
        ) else {
            throw PlatformChartError.invalidURL
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue(sodaUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue(
            "application/json; charset=UTF-8",
            forHTTPHeaderField: "Content-Type"
        )
        request.setValue("=", forHTTPHeaderField: "X-Argus")
        request.setValue(
            "channel=appstore&aid=8478&device_id=1100210274091033",
            forHTTPHeaderField: "x-common-params-v2"
        )
        let json = try await performJSON(request)
        try Task.checkCancellation()
        guard let chart = json["chart"] as? [String: Any] else {
            throw PlatformChartError.service(
                string(json["msg"]) ?? String(localized: "汽水音乐榜单服务暂不可用")
            )
        }
        let rawItems = (chart["track_ranks"] as? [Any]) ?? []
        var tracks: [Track] = []
        for raw in rawItems {
            guard tracks.count < limit,
                  let rank = raw as? [String: Any],
                  let item = rank["track"] as? [String: Any],
                  let track = sodaTrack(from: item) else { continue }
            tracks.append(track)
        }
        return FetchedChart(title: string(chart["title"]), tracks: tracks)
    }

    private static let sodaUserAgent =
        "com.luna.music/100159040 (Linux; U; Android 11; zh_CN; Cronet/TTNetVersion:dd1b0931 2024-06-28 QuicVersion:d299248d 2024-04-09)"

    private static func sodaTrack(from item: [String: Any]) -> Track? {
        guard let songID = nonEmpty(string(item["id"])) else { return nil }
        let title = decodeHTML(string(item["name"]) ?? "")
        guard !title.isEmpty else { return nil }
        let artist = decodeHTML(singerNames(item["artists"]))
        let album = item["album"] as? [String: Any]
        let albumName = decodeHTML(string(album?["name"]) ?? "")
        let albumID = string(album?["id"]) ?? ""
        let duration = positiveDuration(double(item["duration"]).map { $0 / 1000 })
        let cover = sodaCover(album?["url_cover"])
        let (types, typeMap) = qualityPayloads(sodaQualities(item))
        var info: [String: Any] = [
            "id": songID,
            "songmid": songID,
            "name": title,
            "singer": artist.isEmpty ? String(localized: "未知艺人") : artist,
            "artist": artist.isEmpty ? String(localized: "未知艺人") : artist,
            "albumName": albumName,
            "albumId": albumID,
            "source": LXPlatform.qs.rawValue,
            "interval": formatPlayTime(duration),
            "img": imageValue(cover),
            "lrc": NSNull(),
            "types": types,
            "_types": typeMap,
            "typeUrl": [:]
        ]
        if let duration {
            info["_interval"] = duration
        }
        return makeTrack(
            platform: .qs,
            songID: songID,
            title: title,
            artist: artist,
            album: albumName,
            duration: duration,
            coverURL: cover,
            musicInfo: info
        )
    }

    private static func sodaCover(_ value: Any?) -> String? {
        guard let cover = value as? [String: Any],
              let uri = nonEmpty(string(cover["uri"])),
              let urls = cover["urls"] as? [Any],
              let base = urls.compactMap({ nonEmpty(string($0)) }).first,
              let template = nonEmpty(string(cover["template_prefix"])) else {
            return nil
        }
        let directory = base.hasSuffix("/") ? base : base + "/"
        return normalizeCover("\(directory)\(uri)~\(template)-resize:960:960.png")
    }

    /// Soda labels its bit rates as medium/higher/highest/lossless. Map them
    /// onto the app's four quality buckets so the musicInfo `types` payload
    /// stays useful to the custom source.
    private static func sodaQualities(_ item: [String: Any]) -> [ChartQualityEntry] {
        guard let rawRates = item["bit_rates"] as? [Any] else { return [] }
        var entries: [ChartQualityEntry] = []
        for raw in rawRates {
            guard let rate = raw as? [String: Any] else { continue }
            let label = (string(rate["quality"]) ?? "").lowercased()
            let quality: AudioQuality
            switch label {
            case "medium":
                quality = .standard
            case "higher", "highest":
                quality = .high
            case "lossless":
                quality = .lossless
            case "spatial", "hi_res", "hires":
                quality = .hiRes
            default:
                continue
            }
            entries.append(
                ChartQualityEntry(
                    quality: quality,
                    size: formatBytes(double(rate["size"])),
                    hash: nil
                )
            )
        }
        return entries
    }

    // MARK: - NetEase weapi helpers

    private static func weapi(
        _ object: [String: Any]
    ) throws -> (params: String, encSecKey: String) {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: []),
              let text = String(data: data, encoding: .utf8) else {
            throw PlatformChartError.invalidPayload(String(localized: "网易云榜单请求编码失败"))
        }
        let fixedKey = Data("0CoJUm6Qyw8W8jud".utf8)
        let fixedIV = Data("0102030405060708".utf8)
        guard let first = LXCrypto.aesEncrypt(
            Data(text.utf8),
            key: fixedKey,
            iv: fixedIV,
            mode: .cbc
        ) else {
            throw PlatformChartError.service(String(localized: "网易云榜单请求加密失败"))
        }
        let secret = randomBase62(16)
        guard let second = LXCrypto.aesEncrypt(
            Data(first.base64EncodedString().utf8),
            key: Data(secret.utf8),
            iv: fixedIV,
            mode: .cbc
        ) else {
            throw PlatformChartError.service(String(localized: "网易云榜单请求加密失败"))
        }
        guard let encryptedKey = LXCrypto.rawRSA(
            input: Data(String(secret.reversed()).utf8),
            modulusHex: weapiModulusHex,
            exponent: 65_537,
            outputCount: 128
        ) else {
            throw PlatformChartError.service(String(localized: "网易云榜单请求加密失败"))
        }
        return (
            params: second.base64EncodedString(),
            encSecKey: encryptedKey.map { String(format: "%02x", $0) }.joined()
        )
    }

    private static let weapiModulusHex =
        "00e0b509f6259df8642dbc35662901477df22677ec152b5ff68ace615bb7b725152b3ab17a876aea8a5aa76d2e417629ec4ee341f56135fccf695280104e0312ecbda92557c93870114af6c9d05c4f7f0c3685b7a46bee255932575cce10b424d813cfe4875d3e82047b97ddef52741d546b8e289dc6935b3ece0462db0a22b8e7"

    private static func randomBase62(_ count: Int) -> String {
        let chars = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        let bytes = LXCrypto.randomBytes(count)
        return String(bytes.map { chars[Int($0) % chars.count] })
    }

    private static func formEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    // MARK: - Shared helpers

    private struct FetchedChart {
        let title: String?
        let tracks: [Track]
    }

    private struct ChartQualityEntry {
        let quality: AudioQuality
        let size: String?
        let hash: String?
    }

    private static let userAgent = "RoyMMusic-Charts/1.0 (iOS; ChartFetcher)"

    private static func makeURL(_ base: String, _ query: [(String, String)]) -> URL? {
        var components = URLComponents(string: base)
        components?.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        return components?.url
    }

    private static func performData(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw PlatformChartError.invalidPayload(String(localized: "榜单服务没有返回有效响应"))
        }
        guard (200..<300).contains(http.statusCode) else {
            throw PlatformChartError.badStatus(http.statusCode)
        }
        return data
    }

    private static func performJSON(_ request: URLRequest) async throws -> [String: Any] {
        let data = try await performData(request)
        do {
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw PlatformChartError.invalidPayload(String(localized: "榜单服务返回的不是 JSON 对象"))
            }
            return object
        } catch let error as PlatformChartError {
            throw error
        } catch {
            throw PlatformChartError.invalidPayload(String(localized: "榜单服务返回了无法解析的数据"))
        }
    }

    private static func makeEntries(from tracks: [Track]) -> [ChartEntry] {
        var seen: Set<String> = []
        var entries: [ChartEntry] = []
        for track in tracks where seen.insert(track.id).inserted {
            entries.append(
                ChartEntry(rank: entries.count + 1, track: track, badge: nil)
            )
        }
        return entries
    }

    private static func makeTrack(
        platform: LXPlatform,
        songID: String,
        title: String,
        artist: String,
        album: String,
        duration: TimeInterval?,
        coverURL: String?,
        musicInfo: [String: Any]
    ) -> Track? {
        guard !songID.isEmpty, !title.isEmpty else { return nil }
        guard let json = try? encodeMusicInfo(musicInfo) else { return nil }
        return Track(
            id: "remote::\(platform.sourceID)::\(songID)",
            title: title,
            artist: artist.isEmpty ? String(localized: "未知艺人") : artist,
            album: album,
            duration: duration,
            coverURL: normalizeCover(coverURL),
            coverAssetName: nil,
            kind: .remote,
            sourceID: platform.sourceID,
            remoteID: songID,
            resource: nil,
            qualities: [],
            alternates: [],
            lx: LXTrackPayload(
                platform: platform,
                songID: songID,
                musicInfoJSON: json
            )
        )
    }

    private static func encodeMusicInfo(_ info: [String: Any]) throws -> String {
        guard JSONSerialization.isValidJSONObject(info),
              let data = try? JSONSerialization.data(withJSONObject: info, options: []),
              let string = String(data: data, encoding: .utf8) else {
            throw PlatformChartError.invalidPayload(String(localized: "歌曲信息编码失败"))
        }
        return string
    }

    private static func qualityPayloads(
        _ entries: [ChartQualityEntry]
    ) -> (types: [[String: Any]], map: [String: [String: Any]]) {
        var types: [[String: Any]] = []
        var map: [String: [String: Any]] = [:]
        var seen: Set<String> = []
        for entry in entries.sorted(by: { $0.quality < $1.quality }) where seen.insert(entry.quality.rawValue).inserted {
            var item: [String: Any] = ["type": entry.quality.rawValue]
            if let size = nonEmpty(entry.size) {
                item["size"] = size
            }
            if let hash = nonEmpty(entry.hash) {
                item["hash"] = hash
            }
            types.append(item)
            var detail: [String: Any] = [:]
            if let size = nonEmpty(entry.size) {
                detail["size"] = size
            }
            if let hash = nonEmpty(entry.hash) {
                detail["hash"] = hash
            }
            map[entry.quality.rawValue] = detail
        }
        return (types: types, map: map)
    }

    private static func formatBytes(_ bytes: Double?) -> String? {
        guard let bytes, bytes.isFinite, bytes > 0 else { return nil }
        var value = bytes
        let units = ["B", "KB", "MB", "GB", "TB"]
        var index = 0
        while value >= 1024, index < units.count - 1 {
            value /= 1024
            index += 1
        }
        return String(format: "%.2f %@", value, units[index])
    }

    private static func formatPlayTime(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds > 0 else { return "" }
        let total = Int(seconds.rounded())
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private static func parseClock(_ value: String?) -> TimeInterval? {
        guard let value else { return nil }
        let parts = value.split(separator: ":").compactMap { Double($0) }
        guard parts.count == 2 || parts.count == 3 else { return nil }
        if parts.count == 3 {
            return parts[0] * 3600 + parts[1] * 60 + parts[2]
        }
        return parts[0] * 60 + parts[1]
    }

    private static func positiveDuration(_ value: Double?) -> TimeInterval? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return value
    }

    private static func normalizeCover(_ raw: String?) -> String? {
        guard var value = nonEmpty(raw) else { return nil }
        if value.hasPrefix("//") {
            value = "https:" + value
        }
        if value.hasPrefix("http://") {
            value = "https://" + String(value.dropFirst("http://".count))
        }
        return value
    }

    private static func imageValue(_ url: String?) -> Any {
        guard let url, !url.isEmpty else { return NSNull() }
        return url
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.lxTrimmed, !value.isEmpty else { return nil }
        return value
    }

    private static func decodeHTML(_ value: String) -> String {
        var result = value
        let replacements = [
            ("&amp;", "&"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
            ("&apos;", "'"),
            ("&#39;", "'"),
            ("&#x27;", "'"),
            ("&nbsp;", " ")
        ]
        for (entity, replacement) in replacements {
            result = result.replacingOccurrences(of: entity, with: replacement)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func singerNames(_ value: Any?) -> String {
        if let array = value as? [Any] {
            let names = array.compactMap { item -> String? in
                if let dictionary = item as? [String: Any] {
                    return string(dictionary["name"])
                        ?? string(dictionary["author_name"])
                        ?? string(dictionary["singerName"])
                }
                return string(item)
            }.filter { !$0.isEmpty }
            return names.joined(separator: "、")
        }
        if let dictionary = value as? [String: Any] {
            return string(dictionary["name"])
                ?? string(dictionary["author_name"])
                ?? string(dictionary["singerName"])
                ?? ""
        }
        return string(value) ?? ""
    }

    private static func string(_ value: Any?) -> String? {
        JSONTraversal.string(value)
    }

    private static func double(_ value: Any?) -> Double? {
        JSONTraversal.double(value)
    }

    private static func int(_ value: Any?) -> Int? {
        double(value).map { Int($0) }
    }
}
