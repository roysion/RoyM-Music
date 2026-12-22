import Foundation
import Combine

/// Feeds the current lyric line to the Lock Screen / Dynamic Island Live
/// Activity for the active track. Keeping this outside NowPlayingView means
/// lyrics keep advancing after the full-screen player is dismissed or the
/// phone is locked.
@MainActor
final class NowPlayingLyricsCoordinator {
    private let player: PlaybackController
    private let lyricsService: LyricsService
    private let settings: SettingsStore

    private var cancellables: Set<AnyCancellable> = []
    private var loadTask: Task<Void, Never>?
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
                    self?.push(force: true)
                }
            }
            .store(in: &cancellables)

        player.clock.$currentTime
            .throttle(for: .milliseconds(500), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.push(force: false)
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
    }

    func stop() {
        loadTask?.cancel()
        loadTask = nil
        parsedLyrics = nil
        currentTrackID = nil
        lastLineIndex = nil
        LiveLyricsActivityManager.shared.stop()
    }

    private func handleTrackChange() {
        loadTask?.cancel()
        loadTask = nil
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

    private func push(force: Bool) {
        guard settings.settings.lockscreenLyricsEnabled,
              let track = player.currentTrack,
              track.id == currentTrackID else {
            return
        }

        let lines = (parsedLyrics?.isSynced == true) ? (parsedLyrics?.lines ?? []) : []
        let index = parsedLyrics.flatMap { lyrics in
            LyricsTimeline.activeIndex(
                in: lyrics,
                at: player.currentTime,
                offset: settings.settings.lyricsOffset
            )
        }
        let lineChanged = index != lastLineIndex
        let now = Date()

        if !force, !lineChanged, now.timeIntervalSince(lastPushAt) < 5 {
            return
        }

        let current = index.map { lines[$0].text } ?? ""
        let next = index.flatMap { offset in
            offset + 1 < lines.count ? lines[offset + 1].text : nil
        } ?? ""
        let progress = player.duration > 0
            ? min(max(player.currentTime / player.duration, 0), 1)
            : nil

        LiveLyricsActivityManager.shared.update(
            trackTitle: track.title,
            artist: track.artist,
            currentLine: current,
            nextLine: next,
            progress: progress,
            isPlaying: player.isPlaying,
            artwork: LiveLyricsArtworkSource(track: track)
        )
        lastLineIndex = index
        lastPushAt = now
    }
}
