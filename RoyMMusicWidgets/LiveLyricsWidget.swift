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
                            .minimumScaleFactor(0.8)
                        Text(context.state.artist)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    LiveLyricsExpandedLines(state: context.state)
                }
            } compactLeading: {
                LiveBrandGlyph(size: 15)
            } compactTrailing: {
                // Short lyric snapshot (or compact glyph) so the tiny trailing
                // slot never duplicates the title or stretches the island.
                Text(LiveLyricsFormatter.compactText(for: context.state))
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .minimumScaleFactor(0.75)
            } minimal: {
                LiveBrandGlyph(size: 17)
            }
            .keylineTint(LiveLyricsPalette.accentStart)
        }
    }
}

/// Lock Screen presentation: track header, current + secondary lyric line,
/// localized empty state, and a progress bar that advances on its own while
/// playback is running.
struct LiveLyricsLockScreenView: View {
    let state: LiveLyricsAttributes.ContentState

    private var presentation: LiveLyricsPresentation {
        LiveLyricsFormatter.presentation(for: state)
    }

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

            lyricRows
            progressBar
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var lyricRows: some View {
        VStack(alignment: .leading, spacing: 3) {
            if presentation.showsNoLyricsMessage {
                // The header already carries title + artist; never echo them
                // as the big lyric. A quiet localized line states the reason.
                Text("暂无同步歌词")
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            } else if let primary = presentation.primary {
                Text(primary)
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let secondary = presentation.secondary {
                    Text(secondary)
                        .font(.system(size: 14, weight: .medium, design: .rounded))
                        .foregroundStyle(
                            .white.opacity(presentation.secondaryIsTranslation ? 0.68 : 0.52)
                        )
                        // A translation may need two short lines to stay
                        // readable; a next-line preview stays on one.
                        .lineLimit(presentation.secondaryIsTranslation ? 2 : 1)
                        .minimumScaleFactor(0.8)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var progressBar: some View {
        if let progress = state.progress {
            if let interval = LiveLyricsFormatter.progressInterval(for: state) {
                // Anchored to `updatedAt` + duration: advances smoothly without
                // requiring an ActivityKit update every tick.
                ProgressView(timerInterval: interval, countsDown: false) {
                    EmptyView()
                } currentValueLabel: {
                    EmptyView()
                }
                    .progressViewStyle(.linear)
                    .tint(LiveLyricsPalette.accentStart)
                    .frame(maxWidth: .infinity)
                    // Recreate the timer when a new state arrives so its range
                    // is re-anchored instead of keeping the old start date.
                    .id(state.updatedAt)
            } else {
                // Paused, unknown duration, or completed: static snapshot.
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
    }
}

/// Expanded Dynamic Island body: current line on top, translation or next line
/// dimmed underneath, or the localized empty state when no synced lyrics exist.
struct LiveLyricsExpandedLines: View {
    let state: LiveLyricsAttributes.ContentState

    private var presentation: LiveLyricsPresentation {
        LiveLyricsFormatter.presentation(for: state)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if presentation.showsNoLyricsMessage {
                Text("暂无同步歌词")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            } else if let primary = presentation.primary {
                Text(primary)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if let secondary = presentation.secondary {
                    Text(secondary)
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(
                            .white.opacity(presentation.secondaryIsTranslation ? 0.68 : 0.55)
                        )
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 2)
    }
}

/// Decodes artwork once per distinct payload and reuses the result for the
/// header/badge and for the accessibility decision, so a WidgetKit render does
/// not allocate a fresh UIImage every time a view property is read.
final class LiveLyricsArtworkCache: @unchecked Sendable {
    static let shared = LiveLyricsArtworkCache()

    private let lock = NSLock()
    private var lastData: Data?
    private var lastImage: UIImage?

    private init() {}

    func image(for data: Data?) -> UIImage? {
        guard let data else { return nil }
        lock.lock()
        defer { lock.unlock() }
        if data == lastData { return lastImage }
        let image = UIImage(data: data)
        lastData = data
        lastImage = image
        return image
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
        LiveLyricsArtworkCache.shared.image(for: artworkData)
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
        LiveLyricsArtworkCache.shared.image(for: artworkData)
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
