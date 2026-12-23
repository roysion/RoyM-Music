import SwiftUI

struct MiniPlayerView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var player: PlaybackController
    @EnvironmentObject private var settings: SettingsStore

    /// UI-test-only hooks. They replace the indeterminate loading spinner and
    /// the clock-driven progress bar, while leaving playback untouched.
    private var suppressIndeterminateProgress: Bool {
        ProcessInfo.processInfo.arguments.contains("-uiTestsDisableIndeterminateProgress")
    }
    private var freezePlaybackClockUI: Bool {
        ProcessInfo.processInfo.arguments.contains("-uiTestsFreezePlaybackClockUI")
    }

    var body: some View {
        if let track = player.currentTrack {
            ZStack(alignment: .bottom) {
                HStack(spacing: 10) {
                    Button {
                        Haptic.light()
                        app.openPlayer()
                    } label: {
                        HStack(spacing: 11) {
                            ArtworkView(track: track, size: 46, cornerRadius: 14, shadow: false)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(track.title)
                                    .font(LXFont.body(14, weight: .semibold))
                                    .foregroundStyle(LXPalette.textPrimary)
                                    .lineLimit(1)
                                Text(subtitle(for: track))
                                    .font(LXFont.caption(11))
                                    .foregroundStyle(player.errorMessage == nil ? LXPalette.textSecondary : LXPalette.danger)
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        Haptic.light()
                        player.togglePlayPause()
                    } label: {
                        ZStack {
                            Circle()
                                .fill(settings.settings.accent.gradient)
                                .frame(width: 38, height: 38)
                                .shadow(color: settings.settings.accent.primary.opacity(0.32), radius: 9, x: 0, y: 4)

                            if player.isLoading {
                                if suppressIndeterminateProgress {
                                    Image(systemName: "hourglass")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(.white)
                                } else {
                                    ProgressView()
                                        .tint(.white)
                                        .scaleEffect(0.75)
                                }
                            } else {
                                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(.white)
                                    .offset(x: player.isPlaying ? 0 : 1)
                            }
                        }
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(player.isLoading)
                    .accessibilityLabel(
                        player.isPlaying ? String(localized: "暂停") : String(localized: "播放")
                    )

                    Button {
                        Haptic.light()
                        player.next()
                    } label: {
                        Image(systemName: "forward.end.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(LXPalette.textSecondary)
                            .frame(width: 34, height: 38)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSkip)
                    .opacity(canSkip ? 1 : 0.35)
                    .accessibilityLabel("下一首")
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 12)

                if freezePlaybackClockUI {
                    MiniPlayerProgressBar(progress: 0)
                } else {
                    ClockDrivenMiniPlayerProgressBar()
                }
            }
            .frame(height: 68)
            .background {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay {
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .fill(LXPalette.card.opacity(0.30))
                    }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
            }
            .shadow(color: Color.black.opacity(0.18), radius: 22, x: 0, y: 10)
            .accessibilityElement(children: .contain)
        }
    }

    /// A restored session is intentionally paused until the user presses play;
    /// make that state visible instead of looking like a paused live session.
    private func subtitle(for track: Track) -> String {
        if player.errorMessage != nil { return String(localized: "播放失败，点击查看") }
        if player.isRestoredSession { return String(localized: "已恢复上次播放 · 点击继续") }
        return track.artist
    }

    private var canSkip: Bool {
        guard let index = player.currentIndex else { return false }
        return index < player.queue.count - 1 || player.repeatMode == .all
    }
}

/// Visual progress bar used by `MiniPlayerView`. It deliberately does not
/// observe `PlaybackClock`; the live clock is read only by
/// `ClockDrivenMiniPlayerProgressBar`, so UI tests can swap in a static bar
/// without keeping any clock-driven view in the hierarchy.
private struct MiniPlayerProgressBar: View {
    let progress: CGFloat
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.12))
                Capsule()
                    .fill(settings.settings.accent.gradient)
                    .frame(width: max(0, proxy.size.width * progress))
            }
            .frame(height: 2.5)
        }
        .frame(height: 2.5)
        .padding(.horizontal, 14)
        .padding(.bottom, 4)
        .allowsHitTesting(false)
    }
}

private struct ClockDrivenMiniPlayerProgressBar: View {
    @EnvironmentObject private var clock: PlaybackClock

    var body: some View {
        MiniPlayerProgressBar(progress: progress)
    }

    private var progress: CGFloat {
        guard clock.duration > 0 else { return 0 }
        return CGFloat(min(max(clock.currentTime / clock.duration, 0), 1))
    }
}
