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
        /// Title of the playing track.
        var trackTitle: String
        /// Artist name (or the track's subtitle when no artist is known).
        var artist: String
        /// Lyric line that is playing right now.
        var currentLine: String
        /// The lyric line that follows, shown dimmed as a preview.
        var nextLine: String
        /// Normalized playback progress in `0...1`, when known. Drives the
        /// small progress indicator on the Lock Screen.
        var progress: Double?
        /// Whether playback is running; drives the small waveform/pause glyph.
        var isPlaying: Bool
        /// Timestamp of the update. Not required for rendering today, but it
        /// gives the extension (and future stale handling) a wall-clock anchor.
        var updatedAt: Date
        /// Optional encoded track artwork (PNG/JPEG). The widget extension
        /// prefers this over its built-in RoyM default art when present; older
        /// app builds simply omit it and the brand fallback is shown.
        var artworkData: Data?

        init(
            trackTitle: String,
            artist: String,
            currentLine: String,
            nextLine: String,
            progress: Double? = nil,
            isPlaying: Bool,
            updatedAt: Date,
            artworkData: Data? = nil
        ) {
            self.trackTitle = trackTitle
            self.artist = artist
            self.currentLine = currentLine
            self.nextLine = nextLine
            self.progress = progress
            self.isPlaying = isPlaying
            self.updatedAt = updatedAt
            self.artworkData = artworkData
        }
    }

    /// Fixed for the lifetime of one Live Activity. A new activity is started
    /// with a fresh value whenever the previous one has been ended.
    var startedAt: Date
}
