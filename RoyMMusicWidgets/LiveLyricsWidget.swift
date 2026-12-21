import ActivityKit
import Foundation
import SwiftUI
import WidgetKit

/// Dark, glass-like palette matching the app's default "aurora" accent.
/// The extension cannot import the app module, so the few colors it needs are
/// mirrored here.
enum LiveLyricsPalette {
    static let background = Color(red: 14.0 / 255.0, green: 14.0 / 255.0, blue: 21.0 / 255.0)
    static let accentStart = Color(red: 255.0 / 255.0, green: 107.0 / 255.0, blue: 139.0 / 255.0)
    static let accentEnd = Color(red: 139.0 / 255.0, green: 92.0 / 255.0, blue: 246.0 / 255.0)
    static let accentGradient = LinearGradient(
        colors: [accentStart, accentEnd],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

extension LiveLyricsAttributes.ContentState {
    /// Current lyric line, falling back to the track title when the track has
    /// no (synced) lyrics.
    var primaryLine: String {
        let line = currentLine.trimmingCharacters(in: .whitespacesAndNewlines)
        return line.isEmpty ? trackTitle : line
    }

    /// Next lyric line. For tracks without any lyric (empty `currentLine`) the
    /// artist doubles as a subtitle; on the last lyric line this is empty and
    /// the views omit the second row.
    var upcomingLine: String {
        let line = nextLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if !line.isEmpty { return line }
        let current = currentLine.trimmingCharacters(in: .whitespacesAndNewlines)
        return current.isEmpty ? artist : ""
    }
}

/// Live Activity shown on the Lock Screen and in the Dynamic Island.
struct LiveLyricsWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LiveLyricsAttributes.self) { context in
            // Lock Screen / banner presentation.
            LiveLyricsLockScreenView(state: context.state)
                .activityBackgroundTint(LiveLyricsPalette.background.opacity(0.94))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    LiveLyricsNoteBadge(size: 30)
                        .padding(.leading, 2)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Image(systemName: context.state.isPlaying ? "waveform" : "pause.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.65))
                        .padding(.trailing, 2)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 1) {
                        Text(context.state.trackTitle)
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(context.state.artist)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    LiveLyricsExpandedLines(state: context.state)
                }
            } compactLeading: {
                Image(systemName: "music.note")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(LiveLyricsPalette.accentGradient)
            } compactTrailing: {
                Text(context.state.primaryLine)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } minimal: {
                Image(systemName: "music.note")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(LiveLyricsPalette.accentGradient)
            }
            .keylineTint(LiveLyricsPalette.accentStart)
        }
    }
}

/// Lock Screen presentation: track header, current + next lyric line and an
/// optional progress bar.
struct LiveLyricsLockScreenView: View {
    let state: LiveLyricsAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                LiveLyricsNoteBadge(size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(state.trackTitle)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(state.artist)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Image(systemName: state.isPlaying ? "waveform" : "pause.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(LiveLyricsPalette.accentStart.opacity(0.9))
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(state.primaryLine)
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if !state.upcomingLine.isEmpty {
                    Text(state.upcomingLine)
                        .font(.system(size: 14, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
            }

            if let progress = state.progress {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.14))
                        Capsule()
                            .fill(LiveLyricsPalette.accentGradient)
                            .frame(width: max(3, proxy.size.width * CGFloat(progress)))
                    }
                }
                .frame(height: 3)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Expanded Dynamic Island body: current lyric line on top, next line dimmed
/// underneath.
struct LiveLyricsExpandedLines: View {
    let state: LiveLyricsAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(state.primaryLine)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if !state.upcomingLine.isEmpty {
                Text(state.upcomingLine)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 2)
    }
}

/// Small glass-like circular music-note badge shared by the Lock Screen header
/// and the expanded Dynamic Island.
struct LiveLyricsNoteBadge: View {
    let size: CGFloat

    var body: some View {
        Image(systemName: "music.note")
            .font(.system(size: size * 0.46, weight: .bold))
            .foregroundStyle(LiveLyricsPalette.accentGradient)
            .frame(width: size, height: size)
            .background(
                Circle()
                    .fill(Color.white.opacity(0.09))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
            )
    }
}
