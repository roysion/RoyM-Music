import ActivityKit
import Foundation
import SwiftUI
import UIKit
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
                    LiveBrandBadge(artworkData: context.state.artworkData, size: 30)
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
                LiveBrandGlyph(size: 15)
            } compactTrailing: {
                Text(context.state.primaryLine)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } minimal: {
                LiveBrandGlyph(size: 17)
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
                LiveArtworkMark(artworkData: state.artworkData, height: 26)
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

/// Lock Screen header art. Shows the track artwork when the app supplied an
/// encoded thumbnail; otherwise falls back to the vector RoyM wordmark.
struct LiveArtworkMark: View {
    let artworkData: Data?
    var height: CGFloat = 26

    /// Decode once and use the result for both rendering and the
    /// accessibility fallback decision; invalid data must not be announced as
    /// artwork when the brand mark is actually on screen.
    private var artworkImage: UIImage? {
        guard let artworkData else { return nil }
        return UIImage(data: artworkData)
    }

    var body: some View {
        Group {
            if let artworkImage {
                Image(uiImage: artworkImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: height, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: height * 0.26, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: height * 0.26, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
                    }
                    .accessibilityLabel("当前歌曲封面")
            } else {
                RoyMBrandWordmark(glow: true)
                    .frame(width: height * 2.85, height: height)
                    .accessibilityLabel("RoyM音乐默认封面")
            }
        }
    }
}

/// Compact brand tile for the expanded Dynamic Island and any tight slot.
/// Falls back to a gradient tile with the vinyl-record glyph from the RoyM
/// wordmark when no artwork is available.
struct LiveBrandBadge: View {
    let artworkData: Data?
    var size: CGFloat = 30

    private var artworkImage: UIImage? {
        guard let artworkData else { return nil }
        return UIImage(data: artworkData)
    }

    var body: some View {
        Group {
            if let artworkImage {
                Image(uiImage: artworkImage)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
                        .fill(LiveLyricsPalette.accentGradient)
                        .opacity(0.22)
                    LiveBrandGlyph(size: size * 0.58)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.30, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
        }
        .accessibilityLabel(
            artworkImage == nil
                ? String(localized: "RoyM音乐默认封面")
                : String(localized: "当前歌曲封面")
        )
    }
}

/// Gradient vinyl-record glyph derived from the "o" in the RoyM wordmark.
struct LiveBrandGlyph: View {
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(LiveLyricsPalette.accentGradient, lineWidth: max(1.4, size * 0.16))
                .frame(width: size, height: size)
            Circle()
                .fill(LiveLyricsPalette.accentGradient)
                .frame(width: size * 0.22, height: size * 0.22)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
