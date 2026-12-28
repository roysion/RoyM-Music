import Foundation

enum LXPlatformSearchError: LocalizedError {
    case invalidURL
    case badStatus(Int)
    case invalidPayload(String)
    case service(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return String(localized: "无法生成搜索地址")
        case .badStatus(let code):
            return String(localized: "平台搜索返回 HTTP \(code)")
        case .invalidPayload(let message):
            return message
        case .service(let message):
            return message
        }
    }
}

struct LXPlatformSearchItem: Sendable {
    let songID: String
    let title: String
    let artist: String
    let album: String
    let duration: TimeInterval?
    let coverURL: String?
    let musicInfoJSON: String
}

/// Built-in search adapters for the six platforms referenced by the official
/// LX Music custom-source protocol. Custom-source scripts only resolve URLs;
/// these adapters supply the song metadata that the host normally provides.
enum LXPlatformSearch {
    static func search(
        platform: LXPlatform,
        query: String,
        limit: Int
    ) async throws -> [LXPlatformSearchItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let count = max(1, min(limit, 50))
        switch platform {
        case .kw:
            return try await searchKw(query: trimmed, limit: count)
        case .kg:
            return try await searchKg(query: trimmed, limit: count)
        case .tx:
            return try await searchTx(query: trimmed, limit: count)
        case .wy:
            return try await searchWy(query: trimmed, limit: count)
        case .mg:
            return try await searchMg(query: trimmed, limit: count)
        case .qs:
            return try await searchQs(query: trimmed, limit: count)
        }
    }

    // MARK: - Kuwo

    private static func searchKw(query: String, limit: Int) async throws -> [LXPlatformSearchItem] {
        let params = [
            ("client", "kt"),
            ("all", query),
            ("pn", "0"),
            ("rn", "\(limit)"),
            ("uid", "794762570"),
            ("ver", "kwplayer_ar_9.2.2.1"),
            ("vipver", "1"),
            ("show_copyright_off", "1"),
            ("newver", "1"),
            ("ft", "music"),
            ("cluster", "0"),
            ("strategy", "2012"),
            ("encoding", "utf8"),
            ("rformat", "json"),
            ("vermerge", "1"),
            ("mobi", "1"),
            ("issubtitle", "1")
        ]
        guard let url = makeURL("https://search.kuwo.cn/r.s", params) else {
            throw LXPlatformSearchError.invalidURL
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        let json = try await performJSON(request)
        let rawItems = (json["abslist"] as? [Any]) ?? []

        var results: [LXPlatformSearchItem] = []
        var seen: Set<String> = []
        for raw in rawItems {
            guard results.count < limit, let item = raw as? [String: Any] else { continue }
            guard let songID = string(item["MUSICRID"])?
                .replacingOccurrences(of: "MUSIC_", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines),
                !songID.isEmpty,
                seen.insert(songID).inserted else { continue }

            let title = decodeHTML(string(item["SONGNAME"]) ?? "")
            guard !title.isEmpty else { continue }
            let artist = decodeHTML(string(item["ARTIST"]) ?? "")
                .replacingOccurrences(of: "&", with: "、")
            let album = decodeHTML(string(item["ALBUM"]) ?? "")
            let albumID = string(item["ALBUMID"]) ?? ""
            let duration = double(item["DURATION"])
            let qualities = kwQualities(from: string(item["N_MINFO"]) ?? "")
            let (types, typeMap) = qualityPayloads(qualities)
            let cover = kwCoverURL(from: item)

            var info: [String: Any] = [
                "name": title,
                "singer": artist.isEmpty ? String(localized: "未知艺人") : artist,
                "albumName": album,
                "albumId": albumID,
                "source": LXPlatform.kw.rawValue,
                "interval": formatPlayTime(duration),
                "songmid": songID,
                "musicrid": string(item["MUSICRID"]) ?? "MUSIC_\(songID)",
                "img": cover ?? NSNull(),
                "lrc": NSNull(),
                "types": types,
                "_types": typeMap,
                "typeUrl": [:]
            ]
            if let duration {
                info["_interval"] = duration
            }
            let musicInfoJSON = try encodeMusicInfo(info)
            results.append(
                LXPlatformSearchItem(
                    songID: songID,
                    title: title,
                    artist: artist.isEmpty ? String(localized: "未知艺人") : artist,
                    album: album,
                    duration: duration,
                    coverURL: cover,
                    musicInfoJSON: musicInfoJSON
                )
            )
        }
        return results
    }

    private static func kwCoverURL(from item: [String: Any]) -> String? {
        if let raw = string(item["web_albumpic_short"])?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            if raw.hasPrefix("http") { return raw }
            if raw.hasPrefix("//") { return "https:" + raw }
            let sized = raw.replacingOccurrences(
                of: "^[0-9]+/",
                with: "500/",
                options: .regularExpression
            )
            return "https://img1.kuwo.cn/star/albumcover/\(sized)"
        }
        if let raw = string(item["hts_MVPIC"])?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            return raw.hasPrefix("//") ? "https:" + raw : raw
        }
        if let raw = string(item["MVPIC"])?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            return "https://img1.kuwo.cn/wmvpic/\(raw)"
        }
        return nil
    }

    private static func kwQualities(from raw: String) -> [LXQualityEntry] {
        guard !raw.isEmpty else { return [] }
        let regex = try? NSRegularExpression(
            pattern: "level:([^,;]+),bitrate:([0-9]+),format:([^,;]+),size:([^,;]+)"
        )
        var entries: [LXQualityEntry] = []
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
            case "4000": quality = .hiRes
            case "2000": quality = .lossless
            case "320": quality = .high
            case "128": quality = .standard
            default: quality = nil
            }
            guard let quality, seen.insert(quality.rawValue).inserted else { return }
            entries.append(LXQualityEntry(quality: quality, size: size, hash: nil))
        }
        return entries.sorted { $0.quality < $1.quality }
    }

    // MARK: - Kugou

    private static func searchKg(query: String, limit: Int) async throws -> [LXPlatformSearchItem] {
        var primaryError: Error?
        do {
            let primary = try await searchKgPrimary(query: query, limit: limit)
            if !primary.isEmpty {
                return primary
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            primaryError = error
        }

        do {
            let fallback = try await searchKgMobile(query: query, limit: limit)
            if !fallback.isEmpty {
                return fallback
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if let primaryError {
                throw primaryError
            }
            throw error
        }

        if let primaryError {
            throw primaryError
        }
        return []
    }

    private static func searchKgPrimary(
        query: String,
        limit: Int
    ) async throws -> [LXPlatformSearchItem] {
        let params = [
            ("keyword", query),
            ("page", "1"),
            ("pagesize", "\(limit)"),
            ("userid", "0"),
            ("clientver", ""),
            ("platform", "WebFilter"),
            ("filter", "2"),
            ("iscorrection", "1"),
            ("privilege_filter", "0"),
            ("area_code", "1")
        ]
        guard let url = makeURL("https://songsearch.kugou.com/song_search_v2", params) else {
            throw LXPlatformSearchError.invalidURL
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
        let json = try await performJSON(request)
        guard int(json["error_code"]) == 0, let data = json["data"] as? [String: Any] else {
            throw LXPlatformSearchError.service(string(json["error_msg"]) ?? String(localized: "酷狗搜索失败"))
        }
        let lists = (data["lists"] as? [Any]) ?? []

        var results: [LXPlatformSearchItem] = []
        var keys: Set<String> = []
        func append(_ raw: [String: Any]) {
            guard results.count < limit else { return }
            guard let songID = string(raw["Audioid"]), !songID.isEmpty,
                  let hash = string(raw["FileHash"]), !hash.isEmpty else { return }
            let key = "\(songID)|\(hash)"
            guard keys.insert(key).inserted else { return }
            let title = decodeHTML(string(raw["SongName"]) ?? string(raw["OriSongName"]) ?? "")
            guard !title.isEmpty else { return }
            let artist = decodeHTML(singerNames(raw["Singers"]))
            let album = decodeHTML(string(raw["AlbumName"]) ?? "")
            let albumID = string(raw["AlbumID"]) ?? ""
            let duration = double(raw["Duration"])
            var entries: [LXQualityEntry] = []
            if let size = double(raw["FileSize"]), size > 0 {
                entries.append(
                    LXQualityEntry(
                        quality: .standard,
                        size: formatBytes(size),
                        hash: string(raw["FileHash"])
                    )
                )
            }
            if let size = double(raw["HQFileSize"]), size > 0 {
                entries.append(
                    LXQualityEntry(
                        quality: .high,
                        size: formatBytes(size),
                        hash: string(raw["HQFileHash"])
                    )
                )
            }
            if let size = double(raw["SQFileSize"]), size > 0 {
                entries.append(
                    LXQualityEntry(
                        quality: .lossless,
                        size: formatBytes(size),
                        hash: string(raw["SQFileHash"])
                    )
                )
            }
            if let size = double(raw["ResFileSize"]), size > 0 {
                entries.append(
                    LXQualityEntry(
                        quality: .hiRes,
                        size: formatBytes(size),
                        hash: string(raw["ResFileHash"])
                    )
                )
            }
            let (types, typeMap) = qualityPayloads(entries)
            let image = string(raw["Image"])?.replacingOccurrences(of: "{size}", with: "400")
            var info: [String: Any] = [
                "name": title,
                "singer": artist.isEmpty ? String(localized: "未知艺人") : artist,
                "albumName": album,
                "albumId": albumID,
                "source": LXPlatform.kg.rawValue,
                "interval": formatPlayTime(duration),
                "songmid": songID,
                "hash": hash,
                "img": image ?? NSNull(),
                "lrc": NSNull(),
                "types": types,
                "_types": typeMap,
                "typeUrl": [:]
            ]
            if let duration {
                info["_interval"] = duration
            }
            guard let musicInfoJSON = try? encodeMusicInfo(info) else { return }
            results.append(
                LXPlatformSearchItem(
                    songID: songID,
                    title: title,
                    artist: artist.isEmpty ? String(localized: "未知艺人") : artist,
                    album: album,
                    duration: duration,
                    coverURL: image,
                    musicInfoJSON: musicInfoJSON
                )
            )
        }

        let rawItems = lists.compactMap { $0 as? [String: Any] }
        for raw in rawItems {
            append(raw)
            if let children = raw["Grp"] as? [Any] {
                for child in children {
                    if let child = child as? [String: Any] {
                        append(child)
                    }
                }
            }
            if results.count >= limit { break }
        }
        return results
    }

    /// The primary Kugou search endpoint can return an empty list outside
    /// mainland China. The mobile information endpoint has the same catalogue
    /// and serves as a region-friendly fallback.
    private static func searchKgMobile(
        query: String,
        limit: Int
    ) async throws -> [LXPlatformSearchItem] {
        let params = [
            ("format", "json"),
            ("keyword", query),
            ("page", "1"),
            ("pagesize", "\(limit)"),
            ("showtype", "1")
        ]
        guard let url = makeURL("https://mobiles.kugou.com/api/v3/search/song", params) else {
            throw LXPlatformSearchError.invalidURL
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
        let json = try await performJSON(request)
        guard int(json["status"]) == 1,
              int(json["errcode"]) == 0,
              let data = json["data"] as? [String: Any] else {
            throw LXPlatformSearchError.service(string(json["error"]) ?? String(localized: "酷狗搜索失败"))
        }
        let lists = (data["info"] as? [Any]) ?? []

        var results: [LXPlatformSearchItem] = []
        var seen: Set<String> = []
        for raw in lists {
            guard results.count < limit, let item = raw as? [String: Any] else { continue }
            guard let audioID = string(item["audio_id"]) ?? string(item["album_audio_id"]),
                  !audioID.isEmpty,
                  let hash = string(item["hash"]), !hash.isEmpty else { continue }
            let key = "\(audioID)|\(hash)"
            guard seen.insert(key).inserted else { continue }
            let title = decodeHTML(string(item["songname"]) ?? string(item["songname_original"]) ?? "")
            guard !title.isEmpty else { continue }
            let artist = decodeHTML(string(item["singername"]) ?? "")
            let album = decodeHTML(string(item["album_name"]) ?? "")
            let albumID = string(item["album_id"]) ?? ""
            let duration = double(item["duration"])
            var entries: [LXQualityEntry] = []
            if (double(item["filesize"]) ?? 0) > 0 {
                entries.append(
                    LXQualityEntry(
                        quality: .standard,
                        size: formatBytes(double(item["filesize"])),
                        hash: hash.uppercased()
                    )
                )
            }
            if let value = string(item["320hash"]), !value.isEmpty,
               (double(item["320filesize"]) ?? 0) > 0 {
                entries.append(
                    LXQualityEntry(
                        quality: .high,
                        size: formatBytes(double(item["320filesize"])),
                        hash: value.uppercased()
                    )
                )
            }
            if let value = string(item["sqhash"]), !value.isEmpty,
               (double(item["sqfilesize"]) ?? 0) > 0 {
                entries.append(
                    LXQualityEntry(
                        quality: .lossless,
                        size: formatBytes(double(item["sqfilesize"])),
                        hash: value.uppercased()
                    )
                )
            }
            let (types, typeMap) = qualityPayloads(entries)
            var cover: String?
            if let rawCover = string(JSONTraversal.value(at: "trans_param.union_cover", in: item)),
               !rawCover.isEmpty {
                cover = rawCover.replacingOccurrences(of: "{size}", with: "400")
            }
            var info: [String: Any] = [
                "name": title,
                "singer": artist.isEmpty ? String(localized: "未知艺人") : artist,
                "albumName": album,
                "albumId": albumID,
                "source": LXPlatform.kg.rawValue,
                "interval": formatPlayTime(duration),
                "songmid": audioID,
                "hash": hash.uppercased(),
                "img": cover ?? NSNull(),
                "lrc": NSNull(),
                "types": types,
                "_types": typeMap,
                "typeUrl": [:]
            ]
            if let duration { info["_interval"] = duration }
            guard let musicInfoJSON = try? encodeMusicInfo(info) else { continue }
            results.append(
                LXPlatformSearchItem(
                    songID: audioID,
                    title: title,
                    artist: artist.isEmpty ? String(localized: "未知艺人") : artist,
                    album: album,
                    duration: duration,
                    coverURL: cover,
                    musicInfoJSON: musicInfoJSON
                )
            )
        }
        return results
    }

    // MARK: - QQ Music

    private static func searchTx(query: String, limit: Int) async throws -> [LXPlatformSearchItem] {
        let searchID =
            UUID().uuidString.replacingOccurrences(of: "-", with: "")
            + String(format: "%05d", Int.random(in: 0..<100_000))
        let body: [String: Any] = [
            "comm": [
                "_channelid": "0",
                "_os_version": "6.2.9200-2",
                "ct": "19",
                "cv": "2151",
                "guid": "1F70E520B2EAA7D25E11760783C53CA9",
                "patch": "118",
                "psrf_access_token_expiresAt": 0,
                "psrf_qqaccess_token": "",
                "psrf_qqopenid": "",
                "psrf_qqunionid": "",
                "tmeAppID": "qqmusic",
                "tmeLoginType": 0,
                "uin": "0",
                "wid": "7223299733393904640"
            ],
            "music.search.SearchCgiService": [
                "module": "music.search.SearchCgiService",
                "method": "DoSearchForQQMusicDesktop",
                "param": [
                    "grp": 1,
                    "num_per_page": limit,
                    "page_num": 1,
                    "query": query,
                    "remoteplace": "txt.newclient.top",
                    "search_type": 0,
                    "searchid": searchID
                ]
            ]
        ]
        let bodyData = try JSONSerialization.data(withJSONObject: body, options: [])
        guard let bodyText = String(data: bodyData, encoding: .utf8) else {
            throw LXPlatformSearchError.invalidPayload(String(localized: "QQ音乐搜索请求编码失败"))
        }
        let sign = zzcSign(bodyText)
        guard let url = makeURL("https://u.y.qq.com/cgi-bin/musics.fcg", [("sign", sign)]) else {
            throw LXPlatformSearchError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = bodyData
        request.timeoutInterval = 20
        request.setValue("QQMusic 14090508(android 12)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let json = try await performJSON(request)
        guard int(json["code"]) == 0,
              let node = json["music.search.SearchCgiService"] as? [String: Any],
              int(node["code"]) == 0,
              let data = node["data"] as? [String: Any] else {
            throw LXPlatformSearchError.service(string(json["message"]) ?? String(localized: "QQ音乐搜索失败"))
        }
        let bodyNode = data["body"] as? [String: Any]
        let songs = bodyNode?["song"] as? [String: Any]
        let rawItems = (songs?["list"] as? [Any]) ?? (data["item_song"] as? [Any]) ?? []

        var results: [LXPlatformSearchItem] = []
        var seen: Set<String> = []
        for raw in rawItems {
            guard results.count < limit, let item = raw as? [String: Any] else { continue }
            guard let file = item["file"] as? [String: Any],
                  let mediaMID = string(file["media_mid"]), !mediaMID.isEmpty else { continue }
            let songID = string(item["mid"]) ?? mediaMID
            guard !songID.isEmpty, seen.insert(songID).inserted else { continue }
            let title = decodeHTML(string(item["title"]) ?? string(item["name"]) ?? "")
            guard !title.isEmpty else { continue }
            let artist = decodeHTML(singerNames(item["singer"]))
            let album = item["album"] as? [String: Any]
            let albumName = decodeHTML(string(album?["name"]) ?? "")
            let albumMID = string(album?["mid"]) ?? ""

            var cover: String?
            if !albumMID.isEmpty, albumMID != "空" {
                cover = "https://y.gtimg.cn/music/photo_new/T002R500x500M000\(albumMID).jpg"
            } else if let singer = (item["singer"] as? [Any])?.first as? [String: Any],
                      let singerMID = string(singer["mid"]), !singerMID.isEmpty {
                cover = "https://y.gtimg.cn/music/photo_new/T001R500x500M000\(singerMID).jpg"
            }
            let duration = double(item["interval"])
            var entries: [LXQualityEntry] = []
            if (double(file["size_128mp3"]) ?? 0) > 0 {
                entries.append(
                    LXQualityEntry(
                        quality: .standard,
                        size: formatBytes(double(file["size_128mp3"])),
                        hash: nil
                    )
                )
            }
            if (double(file["size_320mp3"]) ?? 0) > 0 {
                entries.append(
                    LXQualityEntry(
                        quality: .high,
                        size: formatBytes(double(file["size_320mp3"])),
                        hash: nil
                    )
                )
            }
            if (double(file["size_flac"]) ?? 0) > 0 {
                entries.append(
                    LXQualityEntry(
                        quality: .lossless,
                        size: formatBytes(double(file["size_flac"])),
                        hash: nil
                    )
                )
            }
            if (double(file["size_hires"]) ?? 0) > 0 {
                entries.append(
                    LXQualityEntry(
                        quality: .hiRes,
                        size: formatBytes(double(file["size_hires"])),
                        hash: nil
                    )
                )
            }
            let (types, typeMap) = qualityPayloads(entries)
            var info: [String: Any] = [
                "name": title,
                "singer": artist.isEmpty ? String(localized: "未知艺人") : artist,
                "albumName": albumName,
                "albumId": albumMID,
                "albumMid": albumMID,
                "source": LXPlatform.tx.rawValue,
                "interval": formatPlayTime(duration),
                "songmid": songID,
                "songId": string(item["id"]) ?? "",
                "strMediaMid": mediaMID,
                "img": cover ?? NSNull(),
                "lrc": NSNull(),
                "types": types,
                "_types": typeMap,
                "typeUrl": [:]
            ]
            if let duration {
                info["_interval"] = duration
            }
            guard let musicInfoJSON = try? encodeMusicInfo(info) else { continue }
            results.append(
                LXPlatformSearchItem(
                    songID: songID,
                    title: title,
                    artist: artist.isEmpty ? String(localized: "未知艺人") : artist,
                    album: albumName,
                    duration: duration,
                    coverURL: cover,
                    musicInfoJSON: musicInfoJSON
                )
            )
        }
        return results
    }

    private static func zzcSign(_ text: String) -> String {
        let hash = LXCrypto.sha1Hex(text)
        let part1 = [23, 14, 6, 36, 16, 40, 7, 19].map { index -> String in
            guard index < hash.count else { return "" }
            return String(hash[hash.index(hash.startIndex, offsetBy: index)])
        }.joined()
        let part2 = [16, 1, 32, 12, 19, 27, 8, 5].map { index -> String in
            guard index < hash.count else { return "" }
            return String(hash[hash.index(hash.startIndex, offsetBy: index)])
        }.joined()
        let scramble: [UInt8] = [
            89, 39, 179, 150, 218, 82, 58, 252, 177, 52,
            186, 123, 120, 64, 242, 133, 143, 161, 121, 179
        ]
        var bytes: [UInt8] = []
        for (index, value) in scramble.enumerated() {
            let start = hash.index(hash.startIndex, offsetBy: index * 2)
            let end = hash.index(start, offsetBy: 2)
            let pair = UInt8(hash[start..<end], radix: 16) ?? 0
            bytes.append(value ^ pair)
        }
        let base64 = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "/", with: "")
            .replacingOccurrences(of: "+", with: "")
            .replacingOccurrences(of: "=", with: "")
        return ("zzc" + part1 + base64 + part2).lowercased()
    }

    // MARK: - NetEase

    private static func searchWy(query: String, limit: Int) async throws -> [LXPlatformSearchItem] {
        let payload: [String: Any] = [
            "s": query,
            "type": 1,
            "limit": limit,
            "offset": 0,
            "total": true,
            "csrf_token": ""
        ]
        let encrypted = try weapi(payload)
        guard let url = URL(string: "https://music.163.com/weapi/cloudsearch/pc") else {
            throw LXPlatformSearchError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        request.httpBody = Data(
            "params=\(formEncode(encrypted.params))&encSecKey=\(formEncode(encrypted.encSecKey))".utf8
        )
        let json = try await performJSON(request)
        guard int(json["code"]) == 200 else {
            throw LXPlatformSearchError.service(string(json["message"]) ?? String(localized: "网易云搜索失败"))
        }
        let songs = (json["result"] as? [String: Any])?["songs"] as? [Any] ?? []

        var results: [LXPlatformSearchItem] = []
        var seen: Set<String> = []
        for raw in songs {
            guard results.count < limit, let item = raw as? [String: Any] else { continue }
            let songID = string(item["id"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !songID.isEmpty, seen.insert(songID).inserted else { continue }
            let title = decodeHTML(string(item["name"]) ?? "")
            guard !title.isEmpty else { continue }
            let artist = decodeHTML(singerNames(item["ar"]))
            let album = item["al"] as? [String: Any]
            let albumName = decodeHTML(string(album?["name"]) ?? "")
            let albumID = string(album?["id"]) ?? ""
            let cover = string(album?["picUrl"])
            let duration = (double(item["dt"]) ?? 0) / 1000.0
            let privilege = item["privilege"] as? [String: Any]
            let maxBR = int(privilege?["maxbr"]) ?? 0
            var entries: [LXQualityEntry] = []
            if string(privilege?["maxBrLevel"]) == "hires" {
                entries.append(
                    LXQualityEntry(
                        quality: .hiRes,
                        size: formatBytes(double((item["hr"] as? [String: Any])?["size"])),
                        hash: nil
                    )
                )
            }
            if maxBR >= 999000 {
                entries.append(
                    LXQualityEntry(
                        quality: .lossless,
                        size: formatBytes(double((item["sq"] as? [String: Any])?["size"])),
                        hash: nil
                    )
                )
            }
            if maxBR >= 320000 {
                entries.append(
                    LXQualityEntry(
                        quality: .high,
                        size: formatBytes(double((item["h"] as? [String: Any])?["size"])),
                        hash: nil
                    )
                )
            }
            if maxBR >= 128000 || entries.isEmpty {
                entries.append(
                    LXQualityEntry(
                        quality: .standard,
                        size: formatBytes(double((item["l"] as? [String: Any])?["size"])),
                        hash: nil
                    )
                )
            }
            let (types, typeMap) = qualityPayloads(entries)
            var info: [String: Any] = [
                "name": title,
                "singer": artist.isEmpty ? String(localized: "未知艺人") : artist,
                "albumName": albumName,
                "albumId": albumID,
                "source": LXPlatform.wy.rawValue,
                "interval": formatPlayTime(duration > 0 ? duration : nil),
                "songmid": item["id"] ?? songID,
                "img": cover ?? NSNull(),
                "lrc": NSNull(),
                "types": types,
                "_types": typeMap,
                "typeUrl": [:]
            ]
            if duration > 0 { info["_interval"] = duration }
            guard let musicInfoJSON = try? encodeMusicInfo(info) else { continue }
            results.append(
                LXPlatformSearchItem(
                    songID: songID,
                    title: title,
                    artist: artist.isEmpty ? String(localized: "未知艺人") : artist,
                    album: albumName,
                    duration: duration > 0 ? duration : nil,
                    coverURL: cover,
                    musicInfoJSON: musicInfoJSON
                )
            )
        }
        return results
    }

    private static func weapi(_ object: [String: Any]) throws -> (params: String, encSecKey: String) {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: []),
              let text = String(data: data, encoding: .utf8) else {
            throw LXPlatformSearchError.invalidPayload(String(localized: "网易云搜索请求编码失败"))
        }
        let fixedKey = Data("0CoJUm6Qyw8W8jud".utf8)
        let fixedIV = Data("0102030405060708".utf8)
        guard let first = LXCrypto.aesEncrypt(Data(text.utf8), key: fixedKey, iv: fixedIV, mode: .cbc) else {
            throw LXPlatformSearchError.service(String(localized: "网易云搜索加密失败"))
        }
        let secret = randomBase62(16)
        guard let second = LXCrypto.aesEncrypt(
            Data(first.base64EncodedString().utf8),
            key: Data(secret.utf8),
            iv: fixedIV,
            mode: .cbc
        ) else {
            throw LXPlatformSearchError.service(String(localized: "网易云搜索加密失败"))
        }
        guard let encryptedKey = LXCrypto.rawRSA(
            input: Data(String(secret.reversed()).utf8),
            modulusHex: weapiModulusHex,
            exponent: 65_537,
            outputCount: 128
        ) else {
            throw LXPlatformSearchError.service(String(localized: "网易云搜索加密失败"))
        }
        return (
            params: second.base64EncodedString(),
            encSecKey: encryptedKey.map { String(format: "%02x", $0) }.joined()
        )
    }

    private static let weapiModulusHex =
        "00e0b509f6259df8642dbc35662901477df22677ec152b5ff68ace615bb7b725152b3ab17a876aea8a5aa76d2e417629ec4ee341f56135fccf695280104e0312ecbda92557c93870114af6c9d05c4f7f0c3685b7a46bee255932575cce10b424d813cfe4875d3e82047b97ddef52741d546b8e289dc6935b3ece0462db0a22b8e7"

    // MARK: - Migu

    private static func searchMg(query: String, limit: Int) async throws -> [LXPlatformSearchItem] {
        let timestamp = String(Int(Date().timeIntervalSince1970 * 1000))
        let deviceID = "963B7AA0D21511ED807EE5846EC87D20"
        let signatureSeed = "6cdc72a439cef99a3418d2a78aa28c73"
        let sign = LXCrypto.md5Hex(
            query + signatureSeed + "yyapp2d16148780a1dcc7408e06336b98cfd50" + deviceID + timestamp
        )
        let switches = #"{"song":1,"album":0,"singer":0,"tagSong":1,"mvSong":0,"bestShow":1,"songlist":0,"lyricSong":0}"#
        let params = [
            ("isCorrect", "0"),
            ("isCopyright", "1"),
            ("searchSwitch", switches),
            ("pageSize", "\(limit)"),
            ("text", query),
            ("pageNo", "1"),
            ("sort", "0"),
            ("sid", "USS")
        ]
        guard let url = makeURL(
            "https://jadeite.migu.cn/music_search/v3/search/searchAll",
            params
        ) else {
            throw LXPlatformSearchError.invalidURL
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("A_music_3.6.1", forHTTPHeaderField: "uiVersion")
        request.setValue(deviceID, forHTTPHeaderField: "deviceId")
        request.setValue(timestamp, forHTTPHeaderField: "timestamp")
        request.setValue(sign, forHTTPHeaderField: "sign")
        request.setValue("0146921", forHTTPHeaderField: "channel")
        request.setValue(
            "Mozilla/5.0 (Linux; U; Android 11.0.0; zh-cn; MI 11 Build/OPR1.170623.032) AppleWebKit/534.30 (KHTML, like Gecko) Version/4.0 Mobile Safari/534.30",
            forHTTPHeaderField: "User-Agent"
        )
        let json = try await performJSON(request)
        guard string(json["code"]) == "000000" else {
            throw LXPlatformSearchError.service(string(json["info"]) ?? String(localized: "咪咕搜索失败"))
        }
        let resultData = json["songResultData"] as? [String: Any]
        let groups = resultData?["resultList"] as? [Any] ?? []

        var results: [LXPlatformSearchItem] = []
        var seen: Set<String> = []
        for group in groups {
            guard results.count < limit else { break }
            let items: [Any]
            if let nested = group as? [Any] {
                items = nested
            } else {
                items = [group]
            }
            for raw in items {
                guard results.count < limit, let item = raw as? [String: Any] else { continue }
                guard let songID = string(item["songId"]), !songID.isEmpty,
                      let copyrightID = string(item["copyrightId"]), !copyrightID.isEmpty,
                      seen.insert(copyrightID).inserted else { continue }
                let title = decodeHTML(string(item["name"]) ?? string(item["songName"]) ?? "")
                guard !title.isEmpty else { continue }
                let artist = decodeHTML(singerNames(item["singerList"]))
                let album = decodeHTML(string(item["album"]) ?? "")
                let albumID = string(item["albumId"]) ?? ""
                let duration = double(item["duration"])
                var cover = string(item["img3"]) ?? string(item["img2"]) ?? string(item["img1"])
                if let value = cover, !value.isEmpty, !value.hasPrefix("http") {
                    cover = "http://d.musicapp.migu.cn" + value
                } else if let value = cover, value.isEmpty {
                    cover = nil
                }
                var entries: [LXQualityEntry] = []
                if let formats = item["audioFormats"] as? [Any] {
                    for format in formats {
                        guard let format = format as? [String: Any] else { continue }
                        let quality: AudioQuality?
                        switch string(format["formatType"]) {
                        case "PQ": quality = .standard
                        case "HQ": quality = .high
                        case "SQ": quality = .lossless
                        case "ZQ24": quality = .hiRes
                        default: quality = nil
                        }
                        guard let quality,
                              entries.contains(where: { $0.quality == quality }) == false else { continue }
                        entries.append(
                            LXQualityEntry(
                                quality: quality,
                                size: formatBytes(double(format["asize"]) ?? double(format["isize"])),
                                hash: nil
                            )
                        )
                    }
                }
                let (types, typeMap) = qualityPayloads(entries)
                var info: [String: Any] = [
                    "name": title,
                    "singer": artist.isEmpty ? String(localized: "未知艺人") : artist,
                    "albumName": album,
                    "albumId": albumID,
                    "source": LXPlatform.mg.rawValue,
                    "interval": formatPlayTime(duration),
                    "songmid": songID,
                    "copyrightId": copyrightID,
                    "img": cover ?? NSNull(),
                    "lrc": NSNull(),
                    "types": types,
                    "_types": typeMap,
                    "typeUrl": [:]
                ]
                if let duration { info["_interval"] = duration }
                if let lrc = string(item["lrcUrl"]) { info["lrcUrl"] = lrc }
                if let mrc = string(item["mrcUrl"]) { info["mrcUrl"] = mrc }
                if let trc = string(item["trcUrl"]) { info["trcUrl"] = trc }
                guard let musicInfoJSON = try? encodeMusicInfo(info) else { continue }
                results.append(
                    LXPlatformSearchItem(
                        songID: songID,
                        title: title,
                        artist: artist.isEmpty ? String(localized: "未知艺人") : artist,
                        album: album,
                        duration: duration,
                        coverURL: cover,
                        musicInfoJSON: musicInfoJSON
                    )
                )
            }
        }
        return results
    }

    // MARK: - Soda Music (汽水音乐)

    /// Soda Music's public car/open search endpoint, as used by the MusicFree
    /// Soda plugin. `search_source=qishui` selects the Soda catalogue. The API
    /// returns the display artist/uploader in `author_info.name`, the cover in
    /// `cover_url`, and the duration in seconds.
    ///
    /// `page` is 1-based. The upstream cursor is expressed as
    /// `real_offset = (page - 1) * limit`; the built-in LX adapter always asks
    /// for the first page, while the MusicFree native fallback can reuse the
    /// same mapping for later pages.
    static func searchQs(
        query: String,
        page: Int = 1,
        limit: Int
    ) async throws -> [LXPlatformSearchItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let count = max(1, min(limit, 50))
        let pageIndex = max(1, page)
        let params = [
            ("keyword", trimmed),
            ("search_type", "music"),
            ("limit", "\(count)"),
            ("real_offset", "\((pageIndex - 1) * count)"),
            ("search_source", "qishui")
        ]
        guard let url = makeURL(
            "https://api-vehicle.volcengine.com/v2/search/type",
            params
        ) else {
            throw LXPlatformSearchError.invalidURL
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        let json = try await performJSON(request)
        if let errno = int(json["errno"]), errno != 0 {
            throw LXPlatformSearchError.service(
                string(json["msg"]) ?? String(localized: "汽水音乐搜索失败")
            )
        }
        guard let data = json["data"] as? [String: Any] else {
            throw LXPlatformSearchError.service(
                string(json["msg"]) ?? String(localized: "汽水音乐搜索失败")
            )
        }
        let rawItems = (data["list"] as? [Any]) ?? []

        var results: [LXPlatformSearchItem] = []
        var seen: Set<String> = []
        for raw in rawItems {
            guard results.count < count, let item = raw as? [String: Any] else { continue }
            guard let songID = nonEmpty(string(item["item_id"])),
                  seen.insert(songID).inserted else { continue }
            let title = decodeHTML(string(item["title"]) ?? "")
            guard !title.isEmpty else { continue }
            let artist = decodeHTML(
                string(JSONTraversal.value(at: "author_info.name", in: item)) ?? ""
            )
            let album = decodeHTML(string(item["collection_name"]) ?? "")
            let albumID = string(item["collection_id"]) ?? ""
            let duration = positiveDuration(double(item["duration"]))
            let cover = nonEmpty(string(item["cover_url"]))
            let displayArtist = artist.isEmpty ? String(localized: "未知艺人") : artist
            // The search endpoint does not expose per-track quality metadata.
            let (types, typeMap) = qualityPayloads([])
            let info: [String: Any] = [
                "id": songID,
                "songmid": songID,
                "name": title,
                "singer": displayArtist,
                "artist": displayArtist,
                "albumName": album,
                "albumId": albumID,
                "source": LXPlatform.qs.rawValue,
                "interval": formatPlayTime(duration),
                "_interval": duration ?? 0,
                "img": cover ?? NSNull(),
                "lrc": NSNull(),
                "types": types,
                "_types": typeMap,
                "typeUrl": [:]
            ]
            guard let musicInfoJSON = try? encodeMusicInfo(info) else { continue }
            results.append(
                LXPlatformSearchItem(
                    songID: songID,
                    title: title,
                    artist: displayArtist,
                    album: album,
                    duration: duration,
                    coverURL: cover,
                    musicInfoJSON: musicInfoJSON
                )
            )
        }
        return results
    }

    // MARK: - Shared helpers

    private struct LXQualityEntry {
        let quality: AudioQuality
        let size: String?
        let hash: String?
    }

    private static let browserUserAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"

    private static func makeURL(_ base: String, _ query: [(String, String)]) -> URL? {
        var components = URLComponents(string: base)
        components?.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        return components?.url
    }

    private static func performJSON(_ request: URLRequest) async throws -> [String: Any] {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LXPlatformSearchError.invalidPayload(String(localized: "搜索服务没有返回有效响应"))
        }
        guard (200..<300).contains(http.statusCode) else {
            throw LXPlatformSearchError.badStatus(http.statusCode)
        }
        do {
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw LXPlatformSearchError.invalidPayload(String(localized: "搜索服务返回的不是 JSON 对象"))
            }
            return object
        } catch let error as LXPlatformSearchError {
            throw error
        } catch {
            throw LXPlatformSearchError.invalidPayload(String(localized: "搜索服务返回了无法解析的数据"))
        }
    }

    private static func encodeMusicInfo(_ info: [String: Any]) throws -> String {
        guard JSONSerialization.isValidJSONObject(info),
              let data = try? JSONSerialization.data(withJSONObject: info, options: []),
              let string = String(data: data, encoding: .utf8) else {
            throw LXPlatformSearchError.invalidPayload(String(localized: "歌曲信息编码失败"))
        }
        return string
    }

    private static func qualityPayloads(
        _ entries: [LXQualityEntry]
    ) -> ([[String: Any]], [String: [String: Any]]) {
        var types: [[String: Any]] = []
        var map: [String: [String: Any]] = [:]
        var seen: Set<String> = []
        for entry in entries where seen.insert(entry.quality.rawValue).inserted {
            var item: [String: Any] = ["type": entry.quality.rawValue]
            if let size = entry.size { item["size"] = size }
            if let hash = entry.hash { item["hash"] = hash }
            types.append(item)
            var detail: [String: Any] = [:]
            if let size = entry.size { detail["size"] = size }
            if let hash = entry.hash { detail["hash"] = hash }
            map[entry.quality.rawValue] = detail
        }
        return (types, map)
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

    private static func positiveDuration(_ value: Double?) -> TimeInterval? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return value
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }

    private static func decodeHTML(_ value: String) -> String {
        var result = value
        let replacements = [
            ("&amp;", "&"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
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
                }
                return string(item)
            }
            return names.joined(separator: "、")
        }
        if let dictionary = value as? [String: Any] {
            return string(dictionary["name"]) ?? ""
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
}
