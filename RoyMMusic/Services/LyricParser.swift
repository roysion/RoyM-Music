import Foundation

/// Parses standard LRC (multiple timestamps per line supported). If a translation
/// LRC is supplied, lines are matched by timestamp and attached to the original.
enum LyricParser {
    static func parse(lrc: String, translation: String? = nil) -> ParsedLyrics {
        var entries = timedEntries(in: lrc)

        if entries.isEmpty {
            let plain = plainLines(in: lrc)
            guard !plain.isEmpty else { return .empty }
            let lines = plain.enumerated().map { index, text in
                LyricsLine(id: index, time: 0, text: text, translation: nil)
            }
            return ParsedLyrics(lines: lines, isSynced: false)
        }

        let translated = timedEntries(in: translation ?? "")
        entries.sort { lhs, rhs in
            if lhs.time == rhs.time { return lhs.order < rhs.order }
            return lhs.time < rhs.time
        }

        var lines: [LyricsLine] = []
        lines.reserveCapacity(entries.count)
        for (index, entry) in entries.enumerated() {
            var matchedTranslation: String?
            if !translated.isEmpty {
                matchedTranslation = translated.first { abs($0.time - entry.time) <= 0.12 }?.text
            }
            lines.append(
                LyricsLine(
                    id: index,
                    time: entry.time,
                    text: entry.text,
                    translation: matchedTranslation
                )
            )
        }
        return ParsedLyrics(lines: lines, isSynced: true)
    }

    private struct TimedEntry {
        let time: TimeInterval
        let text: String
        let order: Int
    }

    private static let timestampRegex = try! NSRegularExpression(
        pattern: "\\[(\\d{1,3}):(\\d{1,2})(?:[.:](\\d{1,3}))?\\]"
    )
    private static let metadataRegex = try! NSRegularExpression(
        pattern: "^\\[[a-zA-Z#]+:.*\\]$"
    )
    private static let wordTimingRegex = try! NSRegularExpression(
        pattern: "<\\d+:\\d+(?:[.:]\\d+)?(?:,\\d+)?>"
    )

    private static func timedEntries(in text: String) -> [TimedEntry] {
        guard !text.isEmpty else { return [] }
        var result: [TimedEntry] = []
        var order = 0

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let nsLine = line as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)
            let matches = timestampRegex.matches(in: line, options: [], range: fullRange)
            guard let last = matches.last else { continue }

            let textStart = last.range.location + last.range.length
            let lyricRange = NSRange(location: textStart, length: nsLine.length - textStart)
            var lyric = nsLine.substring(with: lyricRange).trimmingCharacters(in: .whitespacesAndNewlines)
            lyric = wordTimingRegex.stringByReplacingMatches(
                in: lyric,
                options: [],
                range: NSRange(location: 0, length: (lyric as NSString).length),
                withTemplate: ""
            )
            lyric = lyric.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !lyric.isEmpty else { continue }

            for match in matches {
                let minutes = Double(nsLine.substring(with: match.range(at: 1))) ?? 0
                let seconds = Double(nsLine.substring(with: match.range(at: 2))) ?? 0
                var fraction = 0.0
                if match.range(at: 3).location != NSNotFound {
                    let fractionString = nsLine.substring(with: match.range(at: 3))
                    if let value = Double(fractionString) {
                        fraction = value / pow(10.0, Double(fractionString.count))
                    }
                }
                let entry = TimedEntry(time: minutes * 60 + seconds + fraction, text: lyric, order: order)
                result.append(entry)
                order += 1
            }
        }
        return result
    }

    private static func plainLines(in text: String) -> [String] {
        text.components(separatedBy: .newlines).compactMap { rawLine in
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { return nil }
            let nsLine = line as NSString
            if metadataRegex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: nsLine.length)) != nil {
                return nil
            }
            return line
        }
    }
}
