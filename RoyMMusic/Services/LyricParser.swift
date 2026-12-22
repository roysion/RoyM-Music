import Foundation

/// Parses standard LRC (multiple timestamps per line supported), enhanced LRC
/// with word tags (`<mm:ss.xx>text`), and the LRCLIB Lyricsfile YAML format.
/// If a translation LRC is supplied, lines are matched by timestamp and
/// attached to the original.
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

        // Pair each original line with the closest still-unused translation
        // line. Choosing the nearest (instead of the first within tolerance)
        // keeps translations aligned when two timestamps are close together,
        // and consuming the pair prevents one translation from being attached
        // to several original lines.
        var availableTranslations = timedEntries(in: translation ?? "")
        availableTranslations.sort { lhs, rhs in
            if lhs.time == rhs.time { return lhs.order < rhs.order }
            return lhs.time < rhs.time
        }
        entries.sort { lhs, rhs in
            if lhs.time == rhs.time { return lhs.order < rhs.order }
            return lhs.time < rhs.time
        }

        var lines: [LyricsLine] = []
        lines.reserveCapacity(entries.count)
        for (index, entry) in entries.enumerated() {
            var matchedTranslation: String?
            if let match = closestTranslation(to: entry.time, in: availableTranslations) {
                matchedTranslation = availableTranslations[match].text
                availableTranslations.remove(at: match)
            }
            lines.append(
                LyricsLine(
                    id: index,
                    time: entry.time,
                    text: entry.text,
                    translation: matchedTranslation,
                    words: entry.words
                )
            )
        }
        return ParsedLyrics(lines: lines, isSynced: true)
    }

    /// Index of the translation line nearest to `time`, within the LRC
    /// centisecond tolerance. Ties prefer the earlier translation line.
    private static func closestTranslation(
        to time: TimeInterval,
        in translations: [TimedEntry]
    ) -> Int? {
        guard !translations.isEmpty else { return nil }
        let tolerance: TimeInterval = 0.12
        var bestIndex: Int?
        var bestDelta = tolerance
        for (index, translation) in translations.enumerated() {
            let delta = abs(translation.time - time)
            guard delta <= tolerance else { continue }
            if bestIndex == nil || delta < bestDelta {
                bestIndex = index
                bestDelta = delta
            }
        }
        return bestIndex
    }

    // MARK: - Standard / enhanced LRC

    private struct TimedEntry {
        let time: TimeInterval
        let text: String
        let words: [LyricWord]?
        let order: Int
    }

    private static let timestampRegex = try! NSRegularExpression(
        pattern: "\\[(\\d{1,3}):(\\d{1,2})(?:[.:](\\d{1,3}))?\\]"
    )
    private static let metadataRegex = try! NSRegularExpression(
        pattern: "^\\[[a-zA-Z#]+:.*\\]$"
    )
    /// Matches enhanced LRC word tags such as `<00:12.34>`. A fraction may use
    /// either `.` or `:`, and the legacy `,xxx` suffix is tolerated.
    private static let wordTimingRegex = try! NSRegularExpression(
        pattern: "<(\\d{1,3}):(\\d{1,2})(?:[.:](\\d{1,3}))?(?:,\\d+)?>"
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
            let rawLyric = nsLine.substring(with: lyricRange)
            var lyric = rawLyric.trimmingCharacters(in: .whitespacesAndNewlines)
            lyric = wordTimingRegex.stringByReplacingMatches(
                in: lyric,
                options: [],
                range: NSRange(location: 0, length: (lyric as NSString).length),
                withTemplate: ""
            )
            lyric = lyric.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !lyric.isEmpty else { continue }

            for match in matches {
                let lineTime = timeValue(of: match, in: nsLine)
                let words = parseWords(in: rawLyric, fallbackStart: lineTime)
                let entry = TimedEntry(time: lineTime, text: lyric, words: words, order: order)
                result.append(entry)
                order += 1
            }
        }
        return result
    }

    /// Parses enhanced LRC word tags from the lyric text of a line.
    ///
    /// Each `<time>` tag starts a word whose text runs until the next tag. A tag
    /// with no text after it (an "A2" style closing tag) is treated as the end
    /// time of the previous word instead of starting an empty word. Text before
    /// the first tag is kept as a word starting at the line's own timestamp.
    private static func parseWords(in lyric: String, fallbackStart: TimeInterval) -> [LyricWord]? {
        let nsLyric = lyric as NSString
        let fullRange = NSRange(location: 0, length: nsLyric.length)
        let matches = wordTimingRegex.matches(in: lyric, options: [], range: fullRange)
        guard !matches.isEmpty else { return nil }

        var words: [LyricWord] = []

        let firstTagLocation = matches[0].range.location
        if firstTagLocation > 0 {
            let leading = nsLyric.substring(with: NSRange(location: 0, length: firstTagLocation))
            if !leading.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                words.append(LyricWord(start: fallbackStart, end: nil, text: leading))
            }
        }

        for (index, match) in matches.enumerated() {
            let tagTime = timeValue(of: match, in: nsLyric)
            let contentStart = match.range.location + match.range.length
            let contentEnd = index + 1 < matches.count ? matches[index + 1].range.location : nsLyric.length
            let length = max(0, contentEnd - contentStart)
            let segment = nsLyric.substring(with: NSRange(location: contentStart, length: length))

            if segment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if let lastIndex = words.indices.last, words[lastIndex].end == nil {
                    words[lastIndex].end = max(tagTime, words[lastIndex].start)
                }
                continue
            }
            words.append(LyricWord(start: tagTime, end: nil, text: segment))
        }

        return words.isEmpty ? nil : words
    }

    private static func timeValue(of match: NSTextCheckingResult, in source: NSString) -> TimeInterval {
        let minutes = Double(source.substring(with: match.range(at: 1))) ?? 0
        let seconds = Double(source.substring(with: match.range(at: 2))) ?? 0
        var fraction = 0.0
        if match.range(at: 3).location != NSNotFound {
            let fractionString = source.substring(with: match.range(at: 3))
            if let value = Double(fractionString) {
                fraction = value / pow(10.0, Double(fractionString.count))
            }
        }
        return minutes * 60 + seconds + fraction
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

    // MARK: - LRCLIB Lyricsfile (YAML)

    private struct YAMLPartialLine {
        var order: Int = 0
        var text: String = ""
        var startMs: Double?
        var words: [YAMLPartialWord]?
    }

    private struct YAMLPartialWord {
        var text: String = ""
        var startMs: Double?
        var endMs: Double?
    }

    /// Parses the `lines` sequence of a Lyricsfile YAML document. Only line and
    /// word timing fields are consumed; metadata and the unsynchronized `plain`
    /// block are ignored (LRCLIB also exposes legacy plain/synced LRC, which
    /// callers fall back to when this returns `.empty`).
    ///
    /// This is a deliberately small YAML reader for the subset LRCLIB emits:
    /// block mappings, block sequences, plain scalars, single-quoted scalars,
    /// and double-quoted scalars with the common escapes. Inline flow
    /// collections and anchors are not supported.
    static func parse(lyricsfile yaml: String) -> ParsedLyrics {
        let documentLines = yaml.components(separatedBy: .newlines)
        guard let linesIndex = documentLines.firstIndex(where: { raw in
            guard leadingIndent(of: raw) == 0 else { return false }
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            return trimmed == "lines:" || trimmed == "lines: []"
        }) else { return .empty }
        if documentLines[linesIndex].trimmingCharacters(in: .whitespaces) == "lines: []" {
            return .empty
        }
        let baseIndent = leadingIndent(of: documentLines[linesIndex])

        var parsed: [YAMLPartialLine] = []
        var current: YAMLPartialLine?
        var currentWord: YAMLPartialWord?
        var wordKeyIndent: Int?
        var nextOrder = 0

        func applyLineKey(_ key: String, _ value: String) {
            guard var line = current else { return }
            switch key {
            case "text":
                line.text = scalar(value)
            case "start_ms":
                line.startMs = number(value)
            default:
                break
            }
            current = line
        }

        func applyWordKey(_ key: String, _ value: String) {
            guard var word = currentWord else { return }
            switch key {
            case "text":
                word.text = scalar(value)
            case "start_ms":
                word.startMs = number(value)
            case "end_ms":
                word.endMs = number(value)
            default:
                break
            }
            currentWord = word
        }

        func finishWord() {
            guard let word = currentWord else { return }
            if var line = current {
                line.words = (line.words ?? []) + [word]
                current = line
            }
            currentWord = nil
        }

        func finishLine() {
            finishWord()
            if let line = current,
               !line.text.isEmpty || !(line.words ?? []).isEmpty {
                parsed.append(line)
            }
            current = nil
            wordKeyIndent = nil
        }

        var index = linesIndex + 1
        while index < documentLines.count {
            let raw = documentLines[index]
            index += 1
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let indent = leadingIndent(of: raw)
            // Top-level sequence items may sit at the same indentation as the
            // `lines:` key (which is what LRCLIB writes); the next top-level
            // mapping key ends the sequence.
            if indent < baseIndent { break }
            if indent == baseIndent, !trimmed.hasPrefix("-") { break }

            // Word list item, e.g. "      - text: 'Hello '".
            if let wordKeyIndent, indent >= wordKeyIndent, trimmed.hasPrefix("-") {
                finishWord()
                currentWord = YAMLPartialWord()
                let content = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
                if let pair = keyValue(content) {
                    applyWordKey(pair.key, pair.value)
                }
                continue
            }

            // Lyric line list item, e.g. "  - text: 'Hello'".
            if trimmed.hasPrefix("-") {
                finishLine()
                var line = YAMLPartialLine()
                line.order = nextOrder
                nextOrder += 1
                current = line
                let content = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
                if let pair = keyValue(content) {
                    applyLineKey(pair.key, pair.value)
                }
                continue
            }

            guard let pair = keyValue(trimmed) else { continue }

            if let wordKeyIndent, indent > wordKeyIndent {
                // Fields of the word item started above.
                if currentWord == nil {
                    currentWord = YAMLPartialWord()
                }
                applyWordKey(pair.key, pair.value)
                continue
            }

            if pair.key == "words" {
                finishWord()
                wordKeyIndent = indent
                continue
            }

            if wordKeyIndent != nil {
                finishWord()
                wordKeyIndent = nil
            }
            applyLineKey(pair.key, pair.value)
        }
        finishLine()

        let sorted = parsed.sorted { lhs, rhs in
            let left = lhs.startMs ?? 0
            let right = rhs.startMs ?? 0
            if left == right { return lhs.order < rhs.order }
            return left < right
        }

        var lines: [LyricsLine] = []
        lines.reserveCapacity(sorted.count)
        for partial in sorted {
            guard let startMs = partial.startMs else { continue }
            let lineTime = max(0, startMs / 1000)

            var wordStarts: [(start: TimeInterval, end: TimeInterval?, text: String)] = []
            var lastStart = lineTime
            for partialWord in partial.words ?? [] {
                let start = partialWord.startMs.map { max(0, $0 / 1000) } ?? lastStart
                lastStart = start
                let end = partialWord.endMs.map { max(start, $0 / 1000) }
                let text = partialWord.text
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                wordStarts.append((start, end, text))
            }

            let words: [LyricWord] = wordStarts.enumerated().map { index, item in
                var end = item.end
                if end == nil, index + 1 < wordStarts.count {
                    let next = wordStarts[index + 1].start
                    if next > item.start { end = next }
                }
                return LyricWord(start: item.start, end: end, text: item.text)
            }

            var text = partial.text
            if text.isEmpty {
                text = words.map(\.text).joined()
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }

            lines.append(
                LyricsLine(
                    id: lines.count,
                    time: lineTime,
                    text: text,
                    translation: nil,
                    words: words.isEmpty ? nil : words
                )
            )
        }

        guard !lines.isEmpty else { return .empty }
        return ParsedLyrics(lines: lines, isSynced: true)
    }

    private static func leadingIndent(of line: String) -> Int {
        var count = 0
        for character in line {
            if character == " " {
                count += 1
            } else if character == "\t" {
                count += 4
            } else {
                break
            }
        }
        return count
    }

    private static func keyValue(_ content: String) -> (key: String, value: String)? {
        guard let colon = content.firstIndex(of: ":") else { return nil }
        let key = String(content[..<colon]).trimmingCharacters(in: .whitespaces)
        let remainder = content[content.index(after: colon)...]
        if let first = remainder.first, !first.isWhitespace { return nil }
        return (key, String(remainder).trimmingCharacters(in: .whitespaces))
    }

    private static func number(_ rawValue: String) -> Double? {
        Double(rawValue.trimmingCharacters(in: .whitespaces))
    }

    private static func scalar(_ rawValue: String) -> String {
        var value = rawValue.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("'") {
            guard value.count >= 2, value.hasSuffix("'") else { return value }
            value = String(value.dropFirst().dropLast())
            return value.replacingOccurrences(of: "''", with: "'")
        }
        if value.hasPrefix("\"") {
            guard value.count >= 2, value.hasSuffix("\"") else { return value }
            return unescapeDoubleQuoted(String(value.dropFirst().dropLast()))
        }
        return value
    }

    private static func unescapeDoubleQuoted(_ value: String) -> String {
        let characters = Array(value)
        var result = ""
        var index = 0
        while index < characters.count {
            let character = characters[index]
            guard character == "\\", index + 1 < characters.count else {
                result.append(character)
                index += 1
                continue
            }
            let escaped = characters[index + 1]
            switch escaped {
            case "n":
                result.append("\n")
                index += 2
            case "t":
                result.append("\t")
                index += 2
            case "r":
                result.append("\r")
                index += 2
            case "\"":
                result.append("\"")
                index += 2
            case "\\":
                result.append("\\")
                index += 2
            case "/":
                result.append("/")
                index += 2
            case "u", "U":
                let length = escaped == "u" ? 4 : 8
                let start = index + 2
                let end = start + length
                if end <= characters.count,
                   let scalarValue = UInt32(String(characters[start..<end]), radix: 16),
                   let unicodeScalar = Unicode.Scalar(scalarValue) {
                    result.unicodeScalars.append(unicodeScalar)
                    index = end
                } else {
                    result.append(character)
                    index += 1
                }
            default:
                result.append(escaped)
                index += 2
            }
        }
        return result
    }
}
