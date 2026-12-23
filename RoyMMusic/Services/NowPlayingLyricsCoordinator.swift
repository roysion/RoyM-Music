import Foundation
import Combine
import UIKit

/// Feeds the current lyric line to the Lock Screen / Dynamic Island Live
/// Activity for the active track. Keeping this outside NowPlayingView means
/// lyrics keep advancing after the full-screen player is dismissed or the
/// phone is locked.
@MainActor
final class NowPlayingLyricsCoordinator {
    private let player: PlaybackController
    private let lyricsService: LyricsService
    private let settings: SettingsStore
    /// Live Activity updates use ActivityKit/system UI and can keep XCUITest
    /// from reaching an idle state. UI tests do not cover the Lock Screen
    /// extension, so skip the ActivityKit pipeline under the existing test
    /// launch flag.
    private let isUITest: Bool

    private var cancellables: Set<AnyCancellable> = []
    private var loadTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?
    private var parsedLyrics: ParsedLyrics?
    private var currentTrackID: String?
    private var lastLineIndex: Int?
    private var lastPushAt = Date.distantPast

    init(
        player: PlaybackController,
        lyricsService: LyricsService,
        settings: SettingsStore
    ) {
        self.player = player
        self.lyricsService = lyricsService
        self.settings = settings
        self.isUITest = ProcessInfo.processInfo.arguments.contains("-uiTestsDisableAnimations")

        player.$currentTrack
            .map { $0?.id }
            .removeDuplicates()
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleTrackChange()
                }
            }
            .store(in: &cancellables)

        player.$isPlaying
            .removeDuplicates()
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.push(force: true)
                    self.refreshHeartbeat()
                }
            }
            .store(in: &cancellables)

        // The playback clock emits every 250 ms while audio plays. Waiting for
        // a full half second made line transitions feel late; 250 ms aligns
        // the Live Activity with the full-screen lyrics pane while still
        // coalescing bursts (push() also only pushes on line changes or every
        // five seconds, so ActivityKit is not spammed).
        player.clock.$currentTime
            .throttle(for: .milliseconds(250), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.push(force: false)
                }
            }
            .store(in: &cancellables)

        // Duration can arrive after the track starts (AVPlayer loads it
        // asynchronously). Push once so the progress timer can anchor itself.
        player.clock.$duration
            .removeDuplicates()
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.push(force: true)
                }
            }
            .store(in: &cancellables)

        settings.$settings
            .map(\.lockscreenLyricsEnabled)
            .removeDuplicates()
            .sink { [weak self] enabled in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if enabled {
                        self.handleTrackChange()
                    } else {
                        self.stop()
                        self.handleTrackChange()
                    }
                }
            }
            .store(in: &cancellables)

        // The user offset is normally picked up on the next clock tick, but a
        // paused player produces no ticks. Push immediately so the Lock Screen
        // line follows the offset even while playback is paused.
        settings.$settings
            .map(\.lyricsOffset)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.push(force: true)
                }
            }
            .store(in: &cancellables)

        // Turning translations on/off changes the secondary lyric row but not
        // the line index, so it needs its own push.
        settings.$settings
            .map(\.showTranslation)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.push(force: true)
                }
            }
            .store(in: &cancellables)

        // Lock/unlock does not stop an audio-background app, but pushing on the
        // transition captures the latest line immediately and restarts the
        // heartbeat after the system pauses background work (for example after
        // an audio interruption or while paused).
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.push(force: true)
                    self.refreshHeartbeat()
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.push(force: true)
                    self.refreshHeartbeat()
                }
            }
            .store(in: &cancellables)
    }

    func stop() {
        loadTask?.cancel()
        loadTask = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        parsedLyrics = nil
        currentTrackID = nil
        lastLineIndex = nil
        LiveLyricsActivityManager.shared.stop()
    }

    private func handleTrackChange() {
        guard !isUITest else { return }
        loadTask?.cancel()
        loadTask = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        parsedLyrics = nil
        lastLineIndex = nil
        lastPushAt = .distantPast

        guard let track = player.currentTrack else {
            currentTrackID = nil
            LiveLyricsActivityManager.shared.stop()
            return
        }
        currentTrackID = track.id

        guard settings.settings.lockscreenLyricsEnabled else {
            LiveLyricsActivityManager.shared.stop()
            return
        }

        push(force: true)
        refreshHeartbeat()
        loadTask = Task { [weak self] in
            guard let self else { return }
            let lyrics = await self.lyricsService.lyrics(for: track)
            guard !Task.isCancelled,
                  self.currentTrackID == track.id,
                  self.player.currentTrack?.id == track.id else {
                return
            }
            self.parsedLyrics = lyrics
            self.push(force: true)
        }
    }

    /// Background-safe heartbeat. The AVPlayer time observer and the Combine
    /// throttle above are the primary update path; this one-second task is a
    /// safety net so the Lock Screen still advances if a throttled tick is
    /// deferred while audio keeps the app running in the background. `push`
    /// coalesces it, so it adds no ActivityKit updates beyond the normal
    /// line-change / five-second cadence.
    private func refreshHeartbeat() {
        guard !isUITest else { return }
        heartbeatTask?.cancel()
        heartbeatTask = nil
        guard settings.settings.lockscreenLyricsEnabled,
              player.currentTrack != nil,
              player.isPlaying else {
            return
        }
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                } catch {
                    return
                }
                guard !Task.isCancelled, let self else { return }
                self.push(force: false)
            }
        }
    }

    private func push(force: Bool) {
        guard !isUITest,
              settings.settings.lockscreenLyricsEnabled,
              let track = player.currentTrack,
              track.id == currentTrackID else {
            return
        }

        let lyrics = parsedLyrics
        let hasSyncedLyrics = lyrics?.isSynced == true && !(lyrics?.lines.isEmpty ?? true)
        let lines = hasSyncedLyrics ? (lyrics?.lines ?? []) : []
        let index = hasSyncedLyrics
            ? LyricsTimeline.activeIndex(
                in: lyrics ?? .empty,
                at: player.currentTime,
                offset: settings.settings.lyricsOffset
            )
            : nil
        let lineChanged = index != lastLineIndex
        let now = Date()

        if !force, !lineChanged, now.timeIntervalSince(lastPushAt) < 5 {
            return
        }

        let current = lineText(at: index, in: lines)
        let translation = current.isEmpty
            ? nil
            : translationText(at: index, in: lines, enabled: settings.settings.showTranslation)
        let next = hasSyncedLyrics ? nextPreviewLine(after: index, in: lines) : ""

        // Prefer the loaded duration; fall back to the track metadata when
        // AVPlayer has not reported one yet. Only a positive duration is
        // published so the widget can decide whether to animate the bar.
        let duration = player.duration > 0
            ? player.duration
            : (track.duration ?? 0)
        let progress = duration > 0
            ? min(max(player.currentTime / duration, 0), 1)
            : nil

        LiveLyricsActivityManager.shared.update(
            trackTitle: track.title,
            artist: track.artist,
            currentLine: current,
            nextLine: next,
            progress: progress,
            duration: duration > 0 ? duration : nil,
            isPlaying: player.isPlaying,
            artwork: LiveLyricsArtworkSource(track: track),
            hasSyncedLyrics: hasSyncedLyrics,
            translationLine: translation
        )
        lastLineIndex = index
        lastPushAt = now
    }

    /// Active line text, or an empty string for intros, instrumental gaps and
    /// tracks without timed lyrics. Never substitutes the title or artist.
    private func lineText(at index: Int?, in lines: [LyricsLine]) -> String {
        guard let index, lines.indices.contains(index) else { return "" }
        return lines[index].text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Translation of the active line, only when the user's subtitle setting
    /// is on and the line actually carries one.
    private func translationText(
        at index: Int?,
        in lines: [LyricsLine],
        enabled: Bool
    ) -> String? {
        guard enabled,
              let index,
              lines.indices.contains(index),
              let raw = lines[index].translation else {
            return nil
        }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// The next non-empty line after the active index, skipping timed empty
    /// lines used for instrumental breaks. Before the first lyric (or when no
    /// line is active yet) this previews the first real line.
    private func nextPreviewLine(after index: Int?, in lines: [LyricsLine]) -> String {
        let start = index.map { $0 + 1 } ?? 0
        guard start < lines.count else { return "" }
        for line in lines[start...] {
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return text }
        }
        return ""
    }
}
