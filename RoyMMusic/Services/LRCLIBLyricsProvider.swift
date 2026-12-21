import Foundation

/// Online lyrics fallback backed by LRCLIB (https://lrclib.net).
///
/// LRCLIB is a free, open lyrics database that returns both timestamped LRC and
/// plain lyrics. It requires clients to identify themselves with a User-Agent
/// and has per-IP rate limits, so requests are serialized inside this actor,
/// paced with a small delay, and a 429 Retry-After is honored.
actor LRCLIBLyricsProvider {
    private struct Record: Decodable, Sendable {
        let id: Int?
        let trackName: String?
        let artistName: String?
        let albumName: String?
        let duration: Double?
        let instrumental: Bool?
        let hasWordSync: Bool?
        let syncedLyrics: String?
        let plainLyrics: String?
        let lyricsfile: String?
    }

    private enum ExactLookup {
        case record(Record)
        case notFound
        case unavailable
    }

    private let session: URLSession
    private let userAgent: String
    private var cooldownUntil: Date?
    private var lastRequestAt: Date?

    init(userAgent: String) {
        self.userAgent = userAgent
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 15
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: configuration)
    }

    func lyrics(for track: Track) async -> ParsedLyrics? {
        if let cooldownUntil, Date() < cooldownUntil {
            return nil
        }

        let title = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }

        if !track.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let exact = await fetchExact(track: track)
            switch exact {
            case .record(let record):
                if record.instrumental == true { return nil }
                if let parsed = parse(record) { return parsed }
            case .unavailable:
                return nil
            case .notFound:
                break
            }
        }

        if let cooldownUntil, Date() < cooldownUntil {
            return nil
        }
        return await searchLyrics(track: track)
    }

    private func fetchExact(track: Track) async -> ExactLookup {
        guard let components = makeURL(
            path: "/api/get",
            items: [
                URLQueryItem(
                    name: "track_name",
                    value: track.title.trimmingCharacters(in: .whitespacesAndNewlines)
                ),
                URLQueryItem(
                    name: "artist_name",
                    value: track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
                ),
                URLQueryItem(
                    name: "album_name",
                    value: track.album.trimmingCharacters(in: .whitespacesAndNewlines)
                ),
                URLQueryItem(
                    name: "duration",
                    value: track.duration.flatMap { duration in
                        guard duration >= 1, duration <= 3600 else { return nil }
                        return String(Int(duration.rounded()))
                    }
                )
            ].filter { !($0.value ?? "").isEmpty }
        ), let url = components.url else {
            return .unavailable
        }

        await pace()
        do {
            let (data, response) = try await session.data(for: makeRequest(url: url))
            guard let http = response as? HTTPURLResponse else { return .unavailable }
            if http.statusCode == 429 {
                recordRateLimit(http)
                return .unavailable
            }
            if http.statusCode == 404 {
                return .notFound
            }
            guard http.statusCode == 200 else { return .unavailable }
            let record = try JSONDecoder().decode(Record.self, from: data)
            return .record(record)
        } catch {
            return .unavailable
        }
    }

    private func searchLyrics(track: Track) async -> ParsedLyrics? {
        guard let components = makeURL(
            path: "/api/search",
            items: [
                URLQueryItem(
                    name: "track_name",
                    value: track.title.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            ]
        ), let url = components.url else {
            return nil
        }

        await pace()
        do {
            let (data, response) = try await session.data(for: makeRequest(url: url))
            guard let http = response as? HTTPURLResponse else { return nil }
            if http.statusCode == 429 {
                recordRateLimit(http)
                return nil
            }
            guard http.statusCode == 200 else { return nil }
            let records = try JSONDecoder().decode([Record].self, from: data)
            guard let record = bestRecord(in: records, for: track) else { return nil }
            return parse(record)
        } catch {
            return nil
        }
    }

    private func bestRecord(in records: [Record], for track: Track) -> Record? {
        let title = matchKey(track.title)
        guard !title.isEmpty else { return nil }
        let trackArtistTokens = Set(self.artistTokens(track.artist))
        let album = matchKey(track.album)

        var best: Record?
        var bestScore = Int.min

        for record in records {
            guard record.instrumental != true else { continue }
            let recordTitle = matchKey(record.trackName ?? "")
            guard !recordTitle.isEmpty else { continue }

            let titleScore: Int
            if recordTitle == title {
                titleScore = 50
            } else if recordTitle.contains(title) || title.contains(recordTitle) {
                titleScore = 30
            } else {
                continue
            }

            var score = titleScore
            if let trackDuration = track.duration,
               trackDuration > 0,
               let recordDuration = record.duration,
               recordDuration > 0 {
                let delta = abs(trackDuration - recordDuration)
                if delta <= 2 {
                    score += 40
                } else if delta <= 5 {
                    score += 30
                } else if delta <= 10 {
                    score += 20
                } else if delta <= 20 {
                    score += 5
                } else {
                    score -= 30
                }
            }

            if !trackArtistTokens.isEmpty {
                let overlap = trackArtistTokens
                    .intersection(Set(artistTokens(record.artistName ?? "")))
                    .count
                score += min(overlap, 3) * 10
            }

            if !album.isEmpty, matchKey(record.albumName ?? "") == album {
                score += 5
            }
            if record.syncedLyrics?.isEmpty == false {
                score += 5
            } else if record.plainLyrics?.isEmpty == false {
                score += 1
            }
            if record.hasWordSync == true {
                score += 3
            }

            if score > bestScore {
                bestScore = score
                best = record
            }
        }
        return best
    }

    private func parse(_ record: Record) -> ParsedLyrics? {
        if record.instrumental == true { return nil }

        // Lyricsfile is LRCLIB's complete representation (word-level timing
        // when `hasWordSync` is true, otherwise line-level timing). Prefer it,
        // then fall back to the legacy LRC fields if it is missing or unusable.
        if let lyricsfile = record.lyricsfile?.trimmingCharacters(in: .whitespacesAndNewlines),
           !lyricsfile.isEmpty {
            let parsed = LyricParser.parse(lyricsfile: lyricsfile)
            if !parsed.isEmpty { return parsed }
        }
        if let synced = record.syncedLyrics?.trimmingCharacters(in: .whitespacesAndNewlines),
           !synced.isEmpty {
            let parsed = LyricParser.parse(lrc: synced)
            if !parsed.isEmpty { return parsed }
        }
        if let plain = record.plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines),
           !plain.isEmpty {
            let parsed = LyricParser.parse(lrc: plain)
            if !parsed.isEmpty { return parsed }
        }
        return nil
    }

    private func makeURL(path: String, items: [URLQueryItem]) -> URLComponents? {
        var components = URLComponents(string: "https://lrclib.net\(path)")
        components?.queryItems = items
        return components
    }

    private func makeRequest(url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    private func pace() async {
        if let lastRequestAt {
            let elapsed = Date().timeIntervalSince(lastRequestAt)
            if elapsed < 0.25 {
                let nanoseconds = UInt64((0.25 - elapsed) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanoseconds)
            }
        }
        lastRequestAt = Date()
    }

    private func recordRateLimit(_ response: HTTPURLResponse) {
        let retryAfter = Double(response.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 30
        let capped = min(max(retryAfter, 1), 300)
        let jitter = Double.random(in: 0...min(capped * 0.3, 5))
        cooldownUntil = Date().addingTimeInterval(capped + jitter)
    }

    private func artistTokens(_ text: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",，、/&;；|+")
            .union(.whitespacesAndNewlines)
        return text.components(separatedBy: separators)
            .map { matchKey($0) }
            .filter { !$0.isEmpty }
    }

    private func matchKey(_ text: String) -> String {
        let transliterated = text.applyingTransform(.mandarinToLatin, reverse: false) ?? text
        let folded = transliterated.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: nil
        )
        return folded
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .joined()
    }
}
