import SwiftUI
import Foundation

// MARK: - Timeline helpers

/// Shared timing math for the full lyrics pane and the compact cover preview.
enum LyricsTimeline {
    /// Small lead so a line highlights as its timestamp is crossed even though
    /// the playback clock updates a few times per second.
    static let lookahead: TimeInterval = 0.15

    /// User-configurable lyric offset (seconds). Positive values advance the
    /// lyrics (they appear earlier); the range is clamped so a corrupt or
    /// accidentally huge stored value cannot hide the lyrics entirely.
    static let offsetRange: ClosedRange<TimeInterval> = -10...10

    static func clampedOffset(_ offset: TimeInterval) -> TimeInterval {
        guard offset.isFinite else { return 0 }
        return min(max(offset, offsetRange.lowerBound), offsetRange.upperBound)
    }

    /// Converts playback time into lyric time. This is the only place the
    /// offset is applied; the playback clock and progress bar stay untouched.
    static func adjustedTime(_ playbackTime: TimeInterval, offset: TimeInterval) -> TimeInterval {
        max(0, playbackTime + clampedOffset(offset))
    }

    /// Playback position for a lyric line with the current offset, used when
    /// the user taps a line to seek so the tapped line becomes active.
    static func seekTime(forLyricTime lyricTime: TimeInterval, offset: TimeInterval) -> TimeInterval {
        max(0, lyricTime - clampedOffset(offset))
    }

    static func activeIndex(
        in lyrics: ParsedLyrics,
        at time: TimeInterval,
        offset: TimeInterval = 0
    ) -> Int? {
        guard lyrics.isSynced else { return nil }
        let adjusted = adjustedTime(time, offset: offset)
        return lyrics.lines.lastIndex { $0.time <= adjusted + lookahead }
    }

    /// End of the karaoke fill for a line: the next line's timestamp, falling
    /// back to the track duration (last line) and then a short display window.
    static func lineEndTime(in lyrics: ParsedLyrics, index: Int, duration: TimeInterval) -> TimeInterval {
        guard lyrics.lines.indices.contains(index) else { return max(duration, 0) }
        let start = lyrics.lines[index].time
        if index + 1 < lyrics.lines.count {
            // Skip duplicate/out-of-order timestamps: the fill must end at the
            // next line that actually begins later, never at a timestamp that
            // is equal to or before this line's start.
            if let next = lyrics.lines[(index + 1)...].first(where: { $0.time > start }) {
                return next.time
            }
        }
        let wordEnd = lyrics.lines[index].words?
            .compactMap({ $0.end })
            .filter { $0 > start }
            .max()
        if duration > start {
            return max(duration, wordEnd ?? duration)
        }
        if let wordEnd {
            return wordEnd
        }
        return start + 5
    }

    static func lineProgress(
        in lyrics: ParsedLyrics,
        index: Int,
        at time: TimeInterval,
        duration: TimeInterval,
        offset: TimeInterval = 0
    ) -> Double {
        guard lyrics.lines.indices.contains(index) else { return 0 }
        let start = lyrics.lines[index].time
        let end = lineEndTime(in: lyrics, index: index, duration: duration)
        let adjusted = adjustedTime(time, offset: offset)
        guard end > start else { return adjusted >= start ? 1 : 0 }
        return min(max((adjusted - start) / (end - start), 0), 1)
    }

    /// End of a word: explicit `end_ms`, otherwise the next word's start,
    /// otherwise the line end. A tiny fallback keeps the fill animatable when
    /// the very last word of the track has no end time.
    static func wordEndTime(in line: LyricsLine, wordIndex: Int, lineEnd: TimeInterval) -> TimeInterval {
        guard let words = line.words, words.indices.contains(wordIndex) else { return lineEnd }
        let word = words[wordIndex]
        if let end = word.end, end > word.start { return end }
        if wordIndex + 1 < words.count {
            // Duplicate word starts are possible in malformed enhanced LRC;
            // use the next word that actually starts later.
            if let next = words[(wordIndex + 1)...].first(where: { $0.start > word.start }) {
                return next.start
            }
        }
        if lineEnd > word.start { return lineEnd }
        return word.start + 0.35
    }
}

// MARK: - Karaoke text

/// Draws text with a leading-edge karaoke fill. Used for line-level progress
/// and for the in-progress word of a word-timed line.
struct KaraokeText: View {
    let text: String
    let font: Font
    let baseColor: Color
    let fillColor: Color
    let progress: Double
    let lineLimit: Int?
    let minimumScaleFactor: CGFloat
    let textLineSpacing: CGFloat

    init(
        text: String,
        font: Font,
        baseColor: Color,
        fillColor: Color,
        progress: Double,
        lineLimit: Int? = nil,
        minimumScaleFactor: CGFloat = 1,
        textLineSpacing: CGFloat = 0
    ) {
        self.text = text
        self.font = font
        self.baseColor = baseColor
        self.fillColor = fillColor
        self.progress = progress
        self.lineLimit = lineLimit
        self.minimumScaleFactor = minimumScaleFactor
        self.textLineSpacing = textLineSpacing
    }

    private var clampedProgress: Double {
        min(max(progress, 0), 1)
    }

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private static let uiTestsDisableAnimations =
        ProcessInfo.processInfo.arguments.contains("-uiTestsDisableAnimations")

    var body: some View {
        Text(text)
            .font(font)
            .foregroundStyle(baseColor)
            .lineLimit(lineLimit)
            .minimumScaleFactor(minimumScaleFactor)
            .lineSpacing(textLineSpacing)
            .overlay(alignment: .topLeading) {
                // The mask fills the fill-text bounds; scaling it instead of
                // driving a per-tick GeometryReader avoids a layout pass on
                // every playback clock update.
                Text(text)
                    .font(font)
                    .foregroundStyle(fillColor)
                    .lineLimit(lineLimit)
                    .minimumScaleFactor(minimumScaleFactor)
                    .lineSpacing(textLineSpacing)
                    .mask(alignment: .leading) {
                        Rectangle()
                            .scaleEffect(
                                x: CGFloat(clampedProgress),
                                y: 1,
                                anchor: .leading
                            )
                    }
            }
            // Playback time is published roughly four times per second; a
            // linear tween of the same length keeps the fill visually smooth.
            // Reduced-motion and UI-test builds skip the tween.
            .animation(
                systemReduceMotion || Self.uiTestsDisableAnimations
                    ? nil
                    : .linear(duration: 0.25),
                value: clampedProgress
            )
    }
}

// MARK: - Clock-isolated lyric leaves

/// Owns the playback clock subscription for a lyrics surface and publishes the
/// active line through a binding. The surrounding list therefore refreshes
/// once per line change instead of on every 0.25s clock tick.
private struct LyricsClockDriver: View {
    @EnvironmentObject private var clock: PlaybackClock
    @EnvironmentObject private var settings: SettingsStore
    let lyrics: ParsedLyrics
    @Binding var activeIndex: Int?

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onReceive(clock.$currentTime) { time in
                updateActiveIndex(at: time)
            }
            .onChange(of: settings.settings.lyricsOffset) { _, _ in
                updateActiveIndex(at: clock.currentTime)
            }
            .onChange(of: lyrics) { _, _ in
                updateActiveIndex(at: clock.currentTime)
            }
            .onAppear {
                updateActiveIndex(at: clock.currentTime)
            }
    }

    private func updateActiveIndex(at time: TimeInterval) {
        let index = LyricsTimeline.activeIndex(
            in: lyrics,
            at: time,
            offset: settings.settings.lyricsOffset
        )
        if index != activeIndex {
            activeIndex = index
        }
    }
}

/// Karaoke-filled line that follows the clock by itself. Only the active line
/// in the full pane or cover preview owns one, so clock ticks never rebuild the
/// surrounding list.
private struct ClockDrivenKaraokeLine: View {
    @EnvironmentObject private var clock: PlaybackClock
    @EnvironmentObject private var settings: SettingsStore

    let lyrics: ParsedLyrics
    let lineIndex: Int
    let text: String
    let font: Font
    let baseColor: Color
    let fillColor: Color
    var lineLimit: Int? = nil
    var minimumScaleFactor: CGFloat = 1
    var textLineSpacing: CGFloat = 0

    var body: some View {
        KaraokeText(
            text: text,
            font: font,
            baseColor: baseColor,
            fillColor: fillColor,
            progress: LyricsTimeline.lineProgress(
                in: lyrics,
                index: lineIndex,
                at: clock.currentTime,
                duration: clock.duration,
                offset: settings.settings.lyricsOffset
            ),
            lineLimit: lineLimit,
            minimumScaleFactor: minimumScaleFactor,
            textLineSpacing: textLineSpacing
        )
    }
}

/// Word-colored active line used by the compact cover preview. It observes the
/// clock itself so the preview container updates only when the active line
/// changes.
private struct ClockHighlightedWordsText: View {
    @EnvironmentObject private var clock: PlaybackClock
    @EnvironmentObject private var settings: SettingsStore
    let line: LyricsLine
    let lineIndex: Int
    let lyrics: ParsedLyrics

    var body: some View {
        highlightedText
    }

    private var highlightedText: Text {
        let words = line.words ?? []
        guard !words.isEmpty else {
            return Text(line.text).foregroundStyle(Color.white.opacity(0.42))
        }
        let lineEnd = LyricsTimeline.lineEndTime(
            in: lyrics,
            index: lineIndex,
            duration: clock.duration
        )
        let time = LyricsTimeline.adjustedTime(
            clock.currentTime,
            offset: settings.settings.lyricsOffset
        )
        var result = Text("")
        for (wordIndex, word) in words.enumerated() {
            let end = LyricsTimeline.wordEndTime(
                in: line,
                wordIndex: wordIndex,
                lineEnd: lineEnd
            )
            let color: Color
            if time >= end {
                color = .white
            } else if time >= word.start {
                color = settings.settings.accent.primary
            } else {
                color = Color.white.opacity(0.36)
            }
            result = result + Text(word.text).foregroundStyle(color)
        }
        return result
    }
}

/// Word-timed active line for the full pane. The layout itself reads no clock;
/// each word leaf owns the clock subscription, so only the active line (and not
/// the rest of the lyrics list) follows playback time.
private struct ClockDrivenWordLine: View {
    let line: LyricsLine
    let lineIndex: Int
    let lyrics: ParsedLyrics
    let font: Font

    var body: some View {
        let words = line.words ?? []
        LyricWordFlowLayout(lineSpacing: 4, wordSpacing: 0) {
            ForEach(words.indices, id: \.self) { wordIndex in
                ClockDrivenWord(
                    word: words[wordIndex],
                    wordIndex: wordIndex,
                    line: line,
                    lineIndex: lineIndex,
                    lyrics: lyrics,
                    font: font
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ClockDrivenWord: View {
    @EnvironmentObject private var clock: PlaybackClock
    @EnvironmentObject private var settings: SettingsStore
    let word: LyricWord
    let wordIndex: Int
    let line: LyricsLine
    let lineIndex: Int
    let lyrics: ParsedLyrics
    let font: Font

    var body: some View {
        let lineEnd = LyricsTimeline.lineEndTime(
            in: lyrics,
            index: lineIndex,
            duration: clock.duration
        )
        let end = LyricsTimeline.wordEndTime(
            in: line,
            wordIndex: wordIndex,
            lineEnd: lineEnd
        )
        let progress = wordProgress(start: word.start, end: end)
        if progress >= 1 {
            Text(word.text)
                .font(font)
                .foregroundStyle(Color.white)
        } else if progress <= 0 {
            Text(word.text)
                .font(font)
                .foregroundStyle(Color.white.opacity(0.36))
        } else {
            KaraokeText(
                text: word.text,
                font: font,
                baseColor: Color.white.opacity(0.36),
                fillColor: .white,
                progress: progress
            )
        }
    }

    private func wordProgress(start: TimeInterval, end: TimeInterval) -> Double {
        let time = LyricsTimeline.adjustedTime(
            clock.currentTime,
            offset: settings.settings.lyricsOffset
        )
        guard end > start else { return time >= start ? 1 : 0 }
        return min(max((time - start) / (end - start), 0), 1)
    }
}

// MARK: - Word-synced line layout

/// A wrapping layout for word-synced lyric lines. Each word keeps its own
/// intrinsic width (including trailing whitespace from the source), so
/// per-word fill masks line up with the glyphs as the line wraps.
struct LyricWordFlowLayout: Layout {
    var lineSpacing: CGFloat = 4
    var wordSpacing: CGFloat = 0

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func makeRows(subviews: Subviews, maxWidth: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let measured = subviews[index].sizeThatFits(
                ProposedViewSize(width: maxWidth, height: nil)
            )
            let candidateWidth = current.indices.isEmpty
                ? measured.width
                : current.width + wordSpacing + measured.width
            if !current.indices.isEmpty, candidateWidth > maxWidth {
                rows.append(current)
                current = Row()
            }
            if current.indices.isEmpty {
                current.width = measured.width
                current.height = measured.height
            } else {
                current.width += wordSpacing + measured.width
                current.height = max(current.height, measured.height)
            }
            current.indices.append(index)
        }
        if !current.indices.isEmpty {
            rows.append(current)
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let limit = proposal.width ?? 10_000
        let rows = makeRows(subviews: subviews, maxWidth: limit)
        let totalHeight = rows.reduce(0) { $0 + $1.height }
            + CGFloat(max(rows.count - 1, 0)) * lineSpacing
        let totalWidth = rows.map({ $0.width }).max() ?? 0
        return CGSize(width: min(totalWidth, limit), height: totalHeight)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let rows = makeRows(subviews: subviews, maxWidth: bounds.width)
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX
            for index in row.indices {
                let measured = subviews[index].sizeThatFits(
                    ProposedViewSize(width: bounds.width, height: nil)
                )
                subviews[index].place(
                    at: CGPoint(x: x, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: measured.width, height: measured.height)
                )
                x += measured.width + wordSpacing
            }
            y += row.height + lineSpacing
        }
    }
}

// MARK: - Cover preview

/// Compact karaoke preview shown under the artwork on the cover view. Two-line
/// mode keeps the original pairing (lines 0/1, 2/3, ...); three-line mode uses
/// windows of three lines (0/1/2, 3/4/5, ...). In both modes the active line is
/// karaoke-filled and highlighted, the other lines stay dimmed, even lines lean
/// left and odd lines lean right, and the active line's translation can be
/// shown underneath (dimmer and smaller) when enabled in Settings.
struct LyricsPreview: View {
    let lyrics: ParsedLyrics?

    @EnvironmentObject private var settings: SettingsStore
    /// Updated by `LyricsClockDriver` only when the active line changes, so the
    /// preview itself never re-renders at the playback clock rate.
    @State private var activeIndex: Int?

    /// The stored setting is user-editable, so only an explicit 3 enables the
    /// taller window; everything else keeps the original two-line layout.
    private var windowSize: Int {
        settings.settings.coverLyricsLineCount == 3 ? 3 : 2
    }

    private var inactiveFont: Font {
        LXFont.title(windowSize == 3 ? 15 : 17, weight: .semibold)
    }

    private var activeFont: Font {
        LXFont.title(windowSize == 3 ? 18 : 19, weight: .bold)
    }

    var body: some View {
        if let lyrics, !lyrics.isEmpty {
            previewContent(lyrics)
                .background(
                    LyricsClockDriver(lyrics: lyrics, activeIndex: $activeIndex)
                )
        }
    }

    private func previewIndex(in lyrics: ParsedLyrics) -> Int {
        guard lyrics.isSynced, let index = activeIndex,
              lyrics.lines.indices.contains(index) else { return 0 }
        return index
    }

    private func previewContent(_ lyrics: ParsedLyrics) -> some View {
        let active = previewIndex(in: lyrics)
        let size = windowSize
        let windowStart = active - (active % size)
        let windowEnd = min(windowStart + size, lyrics.lines.count) - 1
        let indices = windowStart <= windowEnd
            ? Array(windowStart...windowEnd)
            : [active]
        let activeLyric = lyrics.lines[active]
        let activeTranslation: String? = settings.settings.showTranslationInPreview
            ? activeLyric.translation.flatMap { $0.isEmpty ? nil : $0 }
            : nil
        let isThreeLine = size == 3

        return VStack(spacing: isThreeLine ? 5 : 7) {
            ForEach(indices, id: \.self) { index in
                previewLine(
                    lyrics.lines[index],
                    index: index,
                    isActive: index == active,
                    alignment: alignment(for: index),
                    lyrics: lyrics
                )

                if index == active, let activeTranslation {
                    translationLine(
                        activeTranslation,
                        alignment: alignment(for: index)
                    )
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, isThreeLine ? 14 : 18)
        .padding(.bottom, isThreeLine ? 10 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            LinearGradient(
                colors: [
                    Color.black.opacity(0),
                    Color.black.opacity(0.52),
                    Color.black.opacity(0.82)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .accessibilityElement(children: .combine)
    }

    /// Keeps the alternating left/right rhythm of the original two-line design.
    private func alignment(for index: Int) -> Alignment {
        index.isMultiple(of: 2) ? .leading : .trailing
    }

    private func translationLine(_ text: String, alignment: Alignment) -> some View {
        Text(text)
            .font(LXFont.caption(windowSize == 3 ? 11.5 : 12.5, weight: .medium))
            .foregroundStyle(Color.white.opacity(0.58))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, alignment: alignment)
            .shadow(color: Color.black.opacity(0.4), radius: 3, x: 0, y: 1)
    }

    @ViewBuilder
    private func previewLine(
        _ line: LyricsLine,
        index: Int,
        isActive: Bool,
        alignment: Alignment,
        lyrics: ParsedLyrics
    ) -> some View {
        if isActive {
            activeLine(line, index: index, alignment: alignment, lyrics: lyrics)
        } else {
            Text(line.text)
                .font(inactiveFont)
                .foregroundStyle(Color.white.opacity(0.36))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, alignment: alignment)
                .shadow(color: Color.black.opacity(0.4), radius: 3, x: 0, y: 1)
        }
    }

    @ViewBuilder
    private func activeLine(
        _ line: LyricsLine,
        index: Int,
        alignment: Alignment,
        lyrics: ParsedLyrics
    ) -> some View {
        let font = activeFont
        if lyrics.isSynced, line.hasWordTiming {
            ClockHighlightedWordsText(line: line, lineIndex: index, lyrics: lyrics)
                .font(font)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, alignment: alignment)
                .shadow(color: Color.black.opacity(0.45), radius: 4, x: 0, y: 1)
        } else if lyrics.isSynced {
            ClockDrivenKaraokeLine(
                lyrics: lyrics,
                lineIndex: index,
                text: line.text,
                font: font,
                baseColor: Color.white.opacity(0.42),
                fillColor: .white,
                lineLimit: 1,
                minimumScaleFactor: 0.7
            )
            .frame(maxWidth: .infinity, alignment: alignment)
            .shadow(color: Color.black.opacity(0.45), radius: 4, x: 0, y: 1)
        } else {
            Text(line.text)
                .font(font)
                .foregroundStyle(Color.white.opacity(0.6))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, alignment: alignment)
                .shadow(color: Color.black.opacity(0.45), radius: 4, x: 0, y: 1)
        }
    }
}

// MARK: - Full lyrics pane

struct LyricsPane: View {
    let lyrics: ParsedLyrics?
    let isLoading: Bool
    let showTranslation: Bool
    let onSeek: (TimeInterval) -> Void
    let onReturn: (() -> Void)?

    @EnvironmentObject private var settings: SettingsStore
    /// Auto-centering pauses briefly after the user drags the lyrics so a
    /// manual browse is not snapped back on the next line change.
    @State private var userScrollPauseUntil = Date.distantPast
    /// Updated by `LyricsClockDriver` only when the active line changes. The
    /// list therefore does not depend on `PlaybackClock` and refreshes once per
    /// line instead of four times a second.
    @State private var activeIndex: Int?
    /// The first active line is positioned without an animation; later line
    /// changes follow it smoothly.
    @State private var hasPositionedActiveLine = false

    init(
        lyrics: ParsedLyrics?,
        isLoading: Bool,
        showTranslation: Bool,
        onSeek: @escaping (TimeInterval) -> Void,
        onReturn: (() -> Void)? = nil
    ) {
        self.lyrics = lyrics
        self.isLoading = isLoading
        self.showTranslation = showTranslation
        self.onSeek = onSeek
        self.onReturn = onReturn
    }

    var body: some View {
        Group {
            if isLoading {
                loadingView
            } else if let lyrics, !lyrics.isEmpty {
                lyricsView(lyrics)
            } else {
                emptyView
            }
        }
    }

    private var loadingView: some View {
        VStack(spacing: 12) {
            ProgressView()
                .tint(Color.white.opacity(0.8))
            Text("正在加载歌词…")
                .font(LXFont.caption(12, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.5))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture {
            returnToCover()
        }
        .accessibilityHint("轻点返回封面")
    }

    private var emptyView: some View {
        VStack(spacing: 12) {
            Image(systemName: "quote.bubble")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.28))
            Text("暂无歌词")
                .font(LXFont.title(21))
                .foregroundStyle(Color.white.opacity(0.8))
            Text(emptyMessage)
                .font(LXFont.caption(12))
                .foregroundStyle(Color.white.opacity(0.42))
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .padding(.horizontal, 30)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture {
            returnToCover()
        }
        .accessibilityHint("轻点返回封面")
    }

    private var emptyMessage: String {
        if settings.settings.useOnlineLyrics {
            return String(localized: "已尝试音源自带歌词和在线歌词库，暂未找到这首歌的歌词。")
        }
        return String(localized: "当前音源未提供歌词，在线歌词已在设置中关闭。")
    }

    private func lyricsView(_ lyrics: ParsedLyrics) -> some View {
        let active = activeIndex.flatMap {
            lyrics.lines.indices.contains($0) ? $0 : nil
        }
        return GeometryReader { outer in
            ZStack {
                // A mask also clips hit testing, so the faded top/bottom of the
                // scroll view gets this full-pane backstop underneath it. A
                // single tap there still returns to the cover view.
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        returnToCover()
                    }

                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 24) {
                            ForEach(lyrics.lines.indices, id: \.self) { index in
                                lyricLine(
                                    lyrics.lines[index],
                                    index: index,
                                    isActive: index == active,
                                    isSynced: lyrics.isSynced,
                                    lyrics: lyrics
                                )
                                .id(lyrics.lines[index].id)
                            }
                        }
                        .padding(.vertical, 110)
                        .padding(.horizontal, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // Fill the viewport so a single tap on any empty area of
                        // the lyrics still returns to the cover view.
                        .frame(minHeight: outer.size.height, alignment: .center)
                        .background {
                            Color.clear
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    returnToCover()
                                }
                        }
                    }
                    .mask {
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0),
                                .init(color: .black, location: 0.12),
                                .init(color: .black, location: 0.88),
                                .init(color: .clear, location: 1)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                    // A drag means the user is browsing away from the current
                    // line. Suppress automatic recentring for a few seconds
                    // without blocking the ScrollView's own pan gesture.
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 10)
                            .onChanged { _ in
                                userScrollPauseUntil = Date().addingTimeInterval(3.5)
                            }
                    )
                    .onChange(of: activeIndex) { _, _ in
                        let animated = hasPositionedActiveLine
                        hasPositionedActiveLine = true
                        scrollToActive(lyrics, proxy: proxy, animated: animated)
                    }
                    .onChange(of: lyrics) { _, _ in
                        DispatchQueue.main.async {
                            scrollToActive(lyrics, proxy: proxy, animated: false)
                        }
                    }
                    .onChange(of: showTranslation) { _, _ in
                        DispatchQueue.main.async {
                            scrollToActive(lyrics, proxy: proxy, animated: false)
                        }
                    }
                    .background(
                        LyricsClockDriver(lyrics: lyrics, activeIndex: $activeIndex)
                    )
                }
            }
        }
        .overlay(alignment: .bottom) {
            Text("轻点返回封面 · 双击歌词跳转")
                .font(LXFont.caption(11, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.32))
                .padding(.bottom, 4)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    /// Each synced line owns an exclusive gesture: a double tap wins and seeks
    /// to the line; otherwise the single tap returns to the cover. Taps outside
    /// the lines (padding, empty areas) hit the background single tap above.
    @ViewBuilder
    private func lyricLine(
        _ line: LyricsLine,
        index: Int,
        isActive: Bool,
        isSynced: Bool,
        lyrics: ParsedLyrics
    ) -> some View {
        let content = lineContent(
            line,
            index: index,
            isActive: isActive,
            isSynced: isSynced,
            lyrics: lyrics
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText(for: line))

        if isSynced {
            content
                .gesture(
                    TapGesture(count: 2)
                        .onEnded { _ in
                            Haptic.light()
                            onSeek(seekTime(for: line))
                        }
                        .exclusively(
                            before: TapGesture(count: 1)
                                .onEnded { _ in
                                    returnToCover()
                                }
                        )
                )
                .accessibilityHint("轻点返回封面，双击跳转到这句歌词")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction {
                    returnToCover()
                }
                .accessibilityAction(named: Text("跳转到这句歌词")) {
                    onSeek(seekTime(for: line))
                }
        } else {
            content
                .onTapGesture {
                    returnToCover()
                }
                .accessibilityHint("轻点返回封面")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction {
                    returnToCover()
                }
        }
    }

    @ViewBuilder
    private func lineContent(
        _ line: LyricsLine,
        index: Int,
        isActive: Bool,
        isSynced: Bool,
        lyrics: ParsedLyrics
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if isActive {
                Capsule()
                    .fill(settings.settings.accent.gradient)
                    .frame(width: 20, height: 3)
                    .padding(.bottom, 2)
                    .transition(.opacity.combined(with: .scale(scale: 0.7)))
            }

            lineText(line, index: index, isActive: isActive, isSynced: isSynced, lyrics: lyrics)

            if showTranslation, let translation = line.translation, !translation.isEmpty {
                Text(translation)
                    .font(LXFont.body(isActive ? 15 : 13, weight: .medium))
                    .foregroundStyle(isActive ? Color.white.opacity(0.7) : Color.white.opacity(0.26))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeInOut(duration: 0.25), value: isActive)
    }

    @ViewBuilder
    private func lineText(
        _ line: LyricsLine,
        index: Int,
        isActive: Bool,
        isSynced: Bool,
        lyrics: ParsedLyrics
    ) -> some View {
        let font = isActive ? LXFont.title(25, weight: .bold) : LXFont.title(21, weight: .semibold)
        if isActive, isSynced, line.hasWordTiming {
            ClockDrivenWordLine(
                line: line,
                lineIndex: index,
                lyrics: lyrics,
                font: font
            )
        } else if isActive, isSynced {
            ClockDrivenKaraokeLine(
                lyrics: lyrics,
                lineIndex: index,
                text: line.text,
                font: font,
                baseColor: Color.white.opacity(0.42),
                fillColor: .white,
                textLineSpacing: 4
            )
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.leading)
        } else {
            Text(line.text)
                .font(font)
                .foregroundStyle(isActive ? Color.white : Color.white.opacity(0.36))
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
        }
    }

    /// Seeks to the playback position where the tapped line becomes active
    /// under the current lyric offset (positive offset = lyrics earlier).
    private func seekTime(for line: LyricsLine) -> TimeInterval {
        LyricsTimeline.seekTime(
            forLyricTime: line.time,
            offset: settings.settings.lyricsOffset
        )
    }

    private func accessibilityText(for line: LyricsLine) -> String {
        if showTranslation, let translation = line.translation, !translation.isEmpty {
            return "\(line.text)，\(translation)"
        }
        return line.text
    }

    private func returnToCover() {
        onReturn?()
    }

    private func scrollToActive(_ lyrics: ParsedLyrics, proxy: ScrollViewProxy, animated: Bool) {
        if animated, Date() < userScrollPauseUntil { return }
        let target = activeIndex.flatMap {
            lyrics.lines.indices.contains($0) ? lyrics.lines[$0].id : nil
        } ?? lyrics.lines.first?.id
        guard let target else { return }
        if animated {
            withAnimation(.spring(response: 0.55, dampingFraction: 0.88)) {
                proxy.scrollTo(target, anchor: .center)
            }
        } else {
            proxy.scrollTo(target, anchor: .center)
        }
    }
}
