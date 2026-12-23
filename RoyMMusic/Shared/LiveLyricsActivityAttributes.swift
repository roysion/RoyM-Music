import Foundation
import ActivityKit

/// Shared description of the "Lock Screen / Dynamic Island lyrics" Live Activity.
///
/// This file is compiled into BOTH the `RoyMMusic` app target and the
/// `RoyMMusicWidgets` WidgetKit extension (see `Scripts/generate_xcodeproj.py`).
/// Keep it free of app-only types such as `Track` or `SettingsStore`: the app
/// writes these values, the extension only renders them.
struct LiveLyricsAttributes: ActivityAttributes, Sendable {
    /// The updatable part of the Live Activity. ActivityKit requires it to be
    /// `Codable` and `Hashable`; the widget extension decodes the same shape
    /// from the activity payload.
    struct ContentState: Codable, Hashable, Sendable {
        /// Title of the playing track. Shown once in the Lock Screen header and
        /// in the Dynamic Island expanded centre; never used as a lyric.
        var trackTitle: String
        /// Artist name (or the track's subtitle when no artist is known).
        var artist: String
        /// Lyric line that is playing right now. Empty when the track has no
        /// synced lyrics and during instrumental gaps. The widget treats an
        /// empty value as "no current line" rather than falling back to the
        /// title or artist.
        var currentLine: String
        /// The next non-empty lyric line, shown dimmed as a preview when the
        /// current line has no translation.
        var nextLine: String
        /// Normalized playback progress in `0...1`, when known. Together with
        /// `duration` and `updatedAt` it anchors the Lock Screen progress bar.
        var progress: Double?
        /// Whether playback is running; drives the small waveform/pause glyph
        /// and whether the progress bar is allowed to advance on its own.
        var isPlaying: Bool
        /// Timestamp of the update. Not required for rendering today, but it
        /// gives the extension (and future stale handling) a wall-clock anchor.
        var updatedAt: Date
        /// Optional encoded track artwork (PNG/JPEG). The widget extension
        /// prefers this over its built-in RoyM default art when present; older
        /// app builds simply omit it and the brand fallback is shown.
        var artworkData: Data?
        /// Track duration in seconds when known. Required to turn `progress`
        /// and `updatedAt` into a self-advancing Lock Screen progress timer;
        /// without it the widget falls back to a static progress bar.
        var duration: Double?
        /// Whether the loaded lyrics are synced. `false` means the track has no
        /// timed lyrics (or lyrics failed to load) and the widget shows a
        /// localized empty state instead of a lyric line.
        var hasSyncedLyrics: Bool
        /// Translation of the active lyric line, present only when the app's
        /// `showTranslation` setting is enabled and the line has a translation.
        /// When present it is preferred over the next-line preview as the
        /// secondary (dimmed) row.
        var translationLine: String?

        init(
            trackTitle: String,
            artist: String,
            currentLine: String,
            nextLine: String,
            progress: Double? = nil,
            isPlaying: Bool,
            updatedAt: Date,
            artworkData: Data? = nil,
            duration: Double? = nil,
            hasSyncedLyrics: Bool = false,
            translationLine: String? = nil
        ) {
            self.trackTitle = trackTitle
            self.artist = artist
            self.currentLine = currentLine
            self.nextLine = nextLine
            self.progress = progress
            self.isPlaying = isPlaying
            self.updatedAt = updatedAt
            self.artworkData = artworkData
            self.duration = duration
            self.hasSyncedLyrics = hasSyncedLyrics
            self.translationLine = translationLine
        }

        private enum CodingKeys: String, CodingKey {
            case trackTitle
            case artist
            case currentLine
            case nextLine
            case progress
            case isPlaying
            case updatedAt
            case artworkData
            case duration
            case hasSyncedLyrics
            case translationLine
        }

        /// Tolerant decoder: activities written by an older app build do not
        /// carry `duration`, `hasSyncedLyrics` or `translationLine`. Those
        /// payloads must still decode so a running activity keeps rendering
        /// after an app update. For the legacy payload, a non-empty lyric line
        /// implies the track had synced lyrics.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            trackTitle = try container.decodeIfPresent(String.self, forKey: .trackTitle) ?? ""
            artist = try container.decodeIfPresent(String.self, forKey: .artist) ?? ""
            currentLine = try container.decodeIfPresent(String.self, forKey: .currentLine) ?? ""
            nextLine = try container.decodeIfPresent(String.self, forKey: .nextLine) ?? ""
            progress = try container.decodeIfPresent(Double.self, forKey: .progress)
            isPlaying = try container.decodeIfPresent(Bool.self, forKey: .isPlaying) ?? false
            updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
            artworkData = try container.decodeIfPresent(Data.self, forKey: .artworkData)
            duration = try container.decodeIfPresent(Double.self, forKey: .duration)
            translationLine = try container.decodeIfPresent(String.self, forKey: .translationLine)
            if let decoded = try container.decodeIfPresent(Bool.self, forKey: .hasSyncedLyrics) {
                hasSyncedLyrics = decoded
            } else {
                let hasLine = !Self.isBlank(currentLine)
                    || !Self.isBlank(nextLine)
                    || !Self.isBlank(translationLine)
                hasSyncedLyrics = hasLine
            }
        }

        private static func isBlank(_ value: String?) -> Bool {
            guard let value else { return true }
            return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// Fixed for the lifetime of one Live Activity. A new activity is started
    /// with a fresh value whenever the previous one has been ended.
    var startedAt: Date
}

/// The already-selected rows the Lock Screen and Dynamic Island should draw.
/// Selection is deliberately separate from the SwiftUI views so the rules for
/// empty lines, instrumental gaps and translations live in one pure place and
/// are shared by both targets.
struct LiveLyricsPresentation: Equatable, Sendable {
    /// Big current row (`nil` when there are no synced lyrics at all).
    let primary: String?
    /// Dimmed second row: translation when available, otherwise the next line.
    let secondary: String?
    /// Whether `secondary` is a translation (affects styling only).
    let secondaryIsTranslation: Bool
    /// Whether a timed lyric is available. Controls whether the empty-state
    /// message or the lyric rows are shown.
    let lyricsAvailable: Bool
    /// Whether the empty-state message should be rendered.
    let showsNoLyricsMessage: Bool
}

/// Pure, testable line selection for the Live Activity.
///
/// Rules:
/// - Never substitute `trackTitle` or `artist` for a lyric line; the header
///   already shows both and duplicating them was the source of the reported
///   "title/artist shown as lyrics" bug.
/// - No synced lyrics -> no primary/secondary rows and `showsNoLyricsMessage`.
/// - Empty/instrumental current line -> compact "♪" placeholder, with the next
///   non-empty line (already chosen by the app) as the preview.
/// - Translation (only sent when `showTranslation` is on) wins over the
///   next-line preview as the secondary row.
enum LiveLyricsFormatter {
    /// Compact placeholder for instrumental gaps, intros and no-lyric tracks.
    static let instrumentalPlaceholder = "♪"
    /// The Dynamic Island compact trailing slot is tiny; bound the lyric so a
    /// long line cannot dominate the island even before SwiftUI truncates it.
    static let maxCompactCharacters = 18

    static func presentation(
        for state: LiveLyricsAttributes.ContentState
    ) -> LiveLyricsPresentation {
        let current = trimmed(state.currentLine)
        let next = trimmed(state.nextLine)
        let translation = trimmed(state.translationLine)

        // `hasSyncedLyrics` is authoritative for new payloads. Older payloads
        // that predate the flag were inferred during decoding; also treat any
        // non-empty row as lyrics so a partially updated activity still shows
        // something useful instead of the empty state.
        let hasLyrics = state.hasSyncedLyrics
            || !current.isEmpty
            || !next.isEmpty
            || !translation.isEmpty
        guard hasLyrics else {
            return LiveLyricsPresentation(
                primary: nil,
                secondary: nil,
                secondaryIsTranslation: false,
                lyricsAvailable: false,
                showsNoLyricsMessage: true
            )
        }

        // Instrumental gap, intro before the first line, or a timed line with
        // empty text: show the compact glyph and preview the next real line.
        // A translation belongs to the current (empty) line, so it is ignored
        // here; the secondary row is the upcoming lyric.
        if current.isEmpty {
            return LiveLyricsPresentation(
                primary: instrumentalPlaceholder,
                secondary: next.isEmpty ? nil : next,
                secondaryIsTranslation: false,
                lyricsAvailable: true,
                showsNoLyricsMessage: false
            )
        }

        if !translation.isEmpty {
            return LiveLyricsPresentation(
                primary: current,
                secondary: translation,
                secondaryIsTranslation: true,
                lyricsAvailable: true,
                showsNoLyricsMessage: false
            )
        }

        return LiveLyricsPresentation(
            primary: current,
            secondary: next.isEmpty ? nil : next,
            secondaryIsTranslation: false,
            lyricsAvailable: true,
            showsNoLyricsMessage: false
        )
    }

    /// Short text for the Dynamic Island compact trailing slot. Falls back to
    /// the compact glyph when there is no lyric to show.
    static func compactText(for state: LiveLyricsAttributes.ContentState) -> String {
        let base = presentation(for: state).primary ?? instrumentalPlaceholder
        guard base.count > maxCompactCharacters else { return base }
        return String(base.prefix(maxCompactCharacters)) + "…"
    }

    /// Timer range for a self-advancing Lock Screen progress bar. Returns `nil`
    /// when the bar should be static: paused, unknown duration/progress, or a
    /// completed track. The range is anchored to `updatedAt` so one state push
    /// animates until the next push (or until the track ends).
    static func progressInterval(
        for state: LiveLyricsAttributes.ContentState
    ) -> ClosedRange<Date>? {
        guard state.isPlaying,
              let duration = state.duration,
              duration.isFinite, duration > 0,
              let progress = state.progress,
              progress.isFinite
        else {
            return nil
        }
        let clamped = min(max(progress, 0), 1)
        let remaining = (1 - clamped) * duration
        guard remaining > 0 else { return nil }
        let start = state.updatedAt.addingTimeInterval(-clamped * duration)
        let end = state.updatedAt.addingTimeInterval(remaining)
        return start <= end ? start...end : nil
    }

    private static func trimmed(_ value: String?) -> String {
        guard let value else { return "" }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
