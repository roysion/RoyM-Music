import Foundation
import AVFoundation
import Combine
import MediaPlayer
import MediaToolbox
import UIKit

enum RepeatMode: String, CaseIterable, Sendable {
    case off
    case all
    case one

    var iconName: String {
        switch self {
        case .off, .all: return "repeat"
        case .one: return "repeat.1"
        }
    }

    var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }
}

/// Sleep-timer selection surfaced to the UI.
enum SleepTimerMode: Equatable, Sendable {
    case minutes(Int)
    case endOfTrack

    var title: String {
        switch self {
        case .minutes(let minutes):
            return "\(minutes) 分钟后停止播放"
        case .endOfTrack:
            return "本曲结束后停止播放"
        }
    }

    var isMinuteTimer: Bool {
        if case .minutes = self { return true }
        return false
    }
}

/// Why the player volume is currently being ramped.
private enum VolumeFadePurpose: Equatable {
    case sleepTimerMinutes
    case sleepTimerEndOfTrack
}

/// A fully resolved and prepared next track sitting in the standby player,
/// waiting for the current track to reach the crossfade window.
private struct PreloadedTrack {
    let token: UUID
    let index: Int
    let track: Track
    let resolved: ResolvedPlayback
    let item: AVPlayerItem
    let dspContext: AudioDSPContext?
    var isReady: Bool
}

/// A resolved and fully prepared upcoming queue item. Up to three are kept so
/// manual and automatic next/previous transitions do not have to wait for
/// network resolution, stream validation and audio-tap setup.
private struct PrefetchedTrack {
    let track: Track
    let resolved: ResolvedPlayback
    let item: AVPlayerItem
    let dspContext: AudioDSPContext?
}

@MainActor
final class PlaybackController: ObservableObject {
    @Published private(set) var currentTrack: Track?
    @Published private(set) var queue: [Track] = []
    @Published private(set) var currentIndex: Int?
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    @Published private(set) var isBuffering = false
    @Published private(set) var isShuffled = false
    @Published private(set) var activeSourceName: String?
    @Published private(set) var activeQuality: AudioQuality?
    @Published var repeatMode: RepeatMode = .off
    @Published var errorMessage: String?
    @Published private(set) var sleepTimerMode: SleepTimerMode?
    @Published private(set) var sleepTimerEndDate: Date?
    @Published private(set) var sleepTimerDescription: String?

    /// High-frequency playback values live in dedicated small stores so views
    /// that only need track/queue state are not invalidated every tick.
    let clock = PlaybackClock()
    let visualizer = PlaybackVisualizerStore()

    var currentTime: TimeInterval { clock.currentTime }
    var duration: TimeInterval { clock.duration }
    var visualizerLevels: [CGFloat] { visualizer.levels }

    private var player = AVPlayer()
    private var standbyPlayer = AVPlayer()
    private let resolver: MediaResolver
    private let library: LibraryStore
    private let settings: SettingsStore
    private var originalQueue: [Track] = []
    private var loadTask: Task<Void, Never>?
    private var loadToken = UUID()
    private var timeObservers: [Any] = []
    private var itemCancellables: Set<AnyCancellable> = []
    private var playerCancellables: Set<AnyCancellable> = []
    private var preloadCancellables: Set<AnyCancellable> = []
    private var artworkImage: UIImage?
    private var lastNowPlayingUpdate = Date.distantPast
    private var wasPlayingBeforeInterruption = false
    private let sleepTimerFadeDuration: TimeInterval = 5
    private let minimumCrossfadeDuration: TimeInterval = 0.5
    private let maximumCrossfadeDuration: TimeInterval = 12

    // Audio processing
    private var currentDSPContext: AudioDSPContext?
    private var visualizerAnalyzer: AudioVisualizerAnalyzer?
    private var visualizerAnalyzerSampleRate: Double = 0
    private var visualizerVisible = false
    private var visualizerTimer: AnyCancellable?
    /// Whether the currently loading item is allowed to attach the audio tap.
    /// A failed attempt is retried once without processing so an unsupported
    /// audio-mix pipeline can never take basic playback down with it.
    private var currentLoadAllowsAudioProcessing = true

    // Volume fade state (sleep timer only; crossfade ramps both players itself)
    private var volumeFadeTask: Task<Void, Never>?
    private var volumeFadeToken = UUID()
    private var activeFadePurpose: VolumeFadePurpose?

    // Preload state: the next track resolved and loaded into `standbyPlayer`.
    private var preloadedTrack: PreloadedTrack?
    private var preloadTask: Task<Void, Never>?
    private var preloadToken = UUID()
    private var failedPreloadIndex: Int?

    // Prepared upcoming items: the next three queue tracks.
    private var prefetchedTracks: [String: PrefetchedTrack] = [:]
    private var prefetchTask: Task<Void, Never>?
    private var prefetchToken = UUID()
    private var prefetchUpcomingIDs: [String] = []
    private let prefetchLookahead = 3
    private var lastAudioSettings: AppSettings?

    // Overlapping crossfade state: both players are audible while these are set.
    private var isCrossfading = false
    private var crossfadeNextIndex: Int?
    private var crossfadeTask: Task<Void, Never>?
    private var crossfadeToken = UUID()

    // Sleep timer state
    private var sleepTimerTask: Task<Void, Never>?
    private var sleepTimerToken = UUID()
    private var sleepTimerFadesOut = true

    init(resolver: MediaResolver, library: LibraryStore, settings: SettingsStore) {
        self.resolver = resolver
        self.library = library
        self.settings = settings
        configureAudioSession()
        configureRemoteCommands()
        observePlayer()
        observeSettings()
        observeVisualizerState()
    }

    // MARK: - Setup

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.allowAirPlay, .allowBluetoothA2DP])
            try session.setActive(true)
        } catch {
            #if DEBUG
            print("[AudioSession] \(error)")
            #endif
        }
    }

    private func activateAudioSession() {
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    private func observePlayer() {
        observeTimeline(for: player)
        observeTimeline(for: standbyPlayer)

        NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                Task { @MainActor [weak self] in
                    self?.handleInterruption(notification)
                }
            }
            .store(in: &playerCancellables)

        NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                Task { @MainActor [weak self] in
                    self?.handleRouteChange(notification)
                }
            }
            .store(in: &playerCancellables)
    }

    /// Both players carry the same timeline observers. Callbacks only act when
    /// the observed player is the currently active one, so swapping
    /// `player`/`standbyPlayer` during a crossfade requires no re-registration.
    private func observeTimeline(for observedPlayer: AVPlayer) {
        let observer = observedPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { [weak self, weak observedPlayer] time in
            guard let observed = observedPlayer else { return }
            Task { @MainActor [weak self, weak observed] in
                guard let self, let observed, self.player === observed else { return }
                self.handleTimeUpdate(time.seconds)
            }
        }
        timeObservers.append(observer)

        observedPlayer.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak observedPlayer] status in
                guard let observed = observedPlayer else { return }
                Task { @MainActor [weak self, weak observed] in
                    guard let self, let observed, self.player === observed else { return }
                    self.isBuffering = status == .waitingToPlayAtSpecifiedRate
                }
            }
            .store(in: &playerCancellables)
    }

    private func observeSettings() {
        settings.$settings
            .sink { [weak self] newSettings in
                Task { @MainActor [weak self] in
                    self?.applySettings(newSettings)
                }
            }
            .store(in: &playerCancellables)
    }

    /// The spectrum analyzer is the only 20 Hz main-thread work. It runs only
    /// while the player is actually on screen and audible.
    func setVisualizerVisible(_ visible: Bool) {
        visualizerVisible = visible
        syncVisualizerTimer()
    }

    private func observeVisualizerState() {
        $isPlaying
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.syncVisualizerTimer()
                }
            }
            .store(in: &playerCancellables)
    }

    private func syncVisualizerTimer() {
        let shouldRun = visualizerVisible
            && settings.settings.visualizerEnabled
            && isPlaying
            && currentDSPContext != nil
        guard shouldRun else {
            visualizerTimer?.cancel()
            visualizerTimer = nil
            clearVisualizerLevels()
            return
        }
        guard visualizerTimer == nil else { return }
        visualizerTimer = Timer.publish(every: 0.05, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.updateVisualizerLevels()
                }
            }
    }

    private func applySettings(_ newSettings: AppSettings) {
        let previous = lastAudioSettings
        let audioChanged = previous == nil
            || previous?.preferredQuality != newSettings.preferredQuality
            || previous?.audioEffect != newSettings.audioEffect
            || previous?.audioEffectIntensity != newSettings.audioEffectIntensity
            || previous?.normalizationEnabled != newSettings.normalizationEnabled
            || previous?.visualizerEnabled != newSettings.visualizerEnabled
        lastAudioSettings = newSettings

        currentDSPContext?.update(
            preset: newSettings.audioEffect,
            normalizationEnabled: newSettings.normalizationEnabled,
            visualizerEnabled: newSettings.visualizerEnabled,
            intensity: Float(newSettings.audioEffectIntensity)
        )
        preloadedTrack?.dspContext?.update(
            preset: newSettings.audioEffect,
            normalizationEnabled: newSettings.normalizationEnabled,
            visualizerEnabled: newSettings.visualizerEnabled,
            intensity: Float(newSettings.audioEffectIntensity)
        )
        if !newSettings.visualizerEnabled {
            clearVisualizerLevels()
        }
        syncVisualizerTimer()
        if !newSettings.crossfadeEnabled {
            cancelCrossfade(restoreVolume: true)
        } else {
            prepareNextTrackForCrossfadeIfNeeded()
        }

        if audioChanged {
            invalidatePrefetchCache()
            prefetchUpcomingTracks()
        }
    }

    private func updateVisualizerLevels() {
        guard visualizerVisible,
              settings.settings.visualizerEnabled,
              isPlaying,
              let context = currentDSPContext else {
            clearVisualizerLevels()
            return
        }
        let sampleRate = context.visualizerSampleRate
        if visualizerAnalyzer == nil || visualizerAnalyzerSampleRate != sampleRate {
            visualizerAnalyzer = AudioVisualizerAnalyzer(sampleRate: sampleRate)
            visualizerAnalyzerSampleRate = sampleRate
        }
        guard let analyzer = visualizerAnalyzer else { return }
        let samples = context.copyLatestVisualizerSamples(count: AudioVisualizerAnalyzer.sampleCount)
        let rawLevels = analyzer.levels(from: samples)
        var newLevels = [CGFloat](repeating: 0, count: AudioVisualizerAnalyzer.bandCount)
        for index in 0..<AudioVisualizerAnalyzer.bandCount {
            let target = CGFloat(rawLevels[index])
            let previous = visualizer.levels.indices.contains(index) ? visualizer.levels[index] : 0
            if target > previous {
                newLevels[index] = previous + (target - previous) * 0.65
            } else {
                newLevels[index] = max(target, previous * 0.88)
            }
        }
        if newLevels != visualizer.levels {
            visualizer.levels = newLevels
        }
    }

    private func clearVisualizerLevels() {
        guard visualizer.levels.contains(where: { $0 != 0 }) else { return }
        visualizer.levels = [CGFloat](repeating: 0, count: AudioVisualizerAnalyzer.bandCount)
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = true
        center.previousTrackCommand.isEnabled = true
        center.changePlaybackPositionCommand.isEnabled = true

        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let position = event.positionTime
            Task { @MainActor [weak self] in self?.seek(to: position) }
            return .success
        }
    }

    // MARK: - Public playback API

    /// Replaces the queue with `context`, starting from `track`. Context lists are
    /// de-duplicated by song identity so cross-source duplicates don't clutter the queue.
    func play(_ track: Track, in context: [Track] = []) {
        var unique: [Track] = []
        var seen: Set<String> = []
        for item in context where seen.insert(item.identityKey).inserted {
            unique.append(item)
        }
        if !seen.contains(track.identityKey) {
            unique.append(track)
            seen.insert(track.identityKey)
        }
        guard !unique.isEmpty else { return }

        invalidatePrefetchCache()
        prepareForUserInitiatedTrackChange()
        let requested = unique.first { $0.identityKey == track.identityKey } ?? track
        originalQueue = unique

        if isShuffled {
            var shuffled = unique.filter { $0.identityKey != requested.identityKey }.shuffled()
            shuffled.insert(requested, at: 0)
            queue = shuffled
            currentIndex = 0
        } else {
            queue = unique
            currentIndex = unique.firstIndex { $0.identityKey == requested.identityKey } ?? 0
        }
        loadAndPlay(requested)
    }

    func togglePlayPause() {
        guard let track = currentTrack else { return }
        if isPlaying {
            pause()
        } else if player.currentItem != nil {
            resume()
        } else if !isLoading {
            loadAndPlay(track)
        }
    }

    func pause() {
        guard isPlaying else { return }
        cancelCrossfade(restoreVolume: true)
        if activeFadePurpose == .sleepTimerEndOfTrack {
            cancelActiveVolumeFade(restoreVolume: true)
        }
        player.pause()
        isPlaying = false
        updateNowPlayingInfo()
    }

    func resume() {
        guard let track = currentTrack else { return }
        guard player.currentItem != nil else {
            if !isLoading { loadAndPlay(track) }
            return
        }
        guard !isPlaying else { return }
        if duration > 0, currentTime >= duration - 0.5 {
            seek(to: 0)
        }
        activateAudioSession()
        player.play()
        isPlaying = true
        updateNowPlayingInfo()
    }

    func next() {
        guard !queue.isEmpty, let index = currentIndex else { return }
        if index < queue.count - 1 {
            prepareForUserInitiatedTrackChange()
            startQueueItem(at: index + 1)
        } else if repeatMode == .all {
            prepareForUserInitiatedTrackChange()
            startQueueItem(at: 0)
        }
    }

    func previous() {
        guard currentTrack != nil else { return }
        if currentTime > 3 {
            seek(to: 0)
            return
        }
        guard !queue.isEmpty, let index = currentIndex else {
            seek(to: 0)
            return
        }
        if index > 0 {
            prepareForUserInitiatedTrackChange()
            startQueueItem(at: index - 1)
        } else if repeatMode == .all {
            prepareForUserInitiatedTrackChange()
            startQueueItem(at: queue.count - 1)
        } else {
            seek(to: 0)
        }
    }

    func seek(to time: TimeInterval) {
        guard currentTrack != nil else { return }
        cancelCrossfade(restoreVolume: true)
        if activeFadePurpose == .sleepTimerEndOfTrack {
            cancelActiveVolumeFade(restoreVolume: true)
        }
        let upper = duration > 0 ? duration : max(0, time)
        let clamped = min(max(time, 0), upper)
        player.seek(
            to: CMTime(seconds: clamped, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
        clock.currentTime = clamped
        updateNowPlayingInfo()
    }

    func jump(toQueueIndex index: Int) {
        guard queue.indices.contains(index) else { return }
        prepareForUserInitiatedTrackChange()
        startQueueItem(at: index)
    }

    /// Adds a song to the queue only if it isn't already queued.
    func playNext(_ track: Track) {
        guard !queue.contains(where: { $0.identityKey == track.identityKey }) else { return }
        if queue.isEmpty || currentTrack == nil {
            play(track, in: [track])
            return
        }
        cancelCrossfade(restoreVolume: true)
        if let index = currentIndex, index < queue.count {
            queue.insert(track, at: index + 1)
        } else {
            queue.append(track)
        }
        if !originalQueue.contains(where: { $0.identityKey == track.identityKey }) {
            if let current = currentTrack,
               let originalIndex = originalQueue.firstIndex(where: { $0.identityKey == current.identityKey }) {
                originalQueue.insert(track, at: min(originalIndex + 1, originalQueue.count))
            } else {
                originalQueue.append(track)
            }
        }
        invalidatePrefetchCache()
        prefetchUpcomingTracks()
    }

    /// Reorders the active queue while preserving the playing track. Shuffle
    /// mode has a separate original-order model, so reordering is disabled
    /// while shuffled.
    func moveQueue(fromOffsets source: IndexSet, toOffset destination: Int) {
        guard !isShuffled, queue.count > 1, !source.isEmpty else { return }
        cancelCrossfade(restoreVolume: true)
        let currentIdentity = currentTrack?.identityKey
        var reordered = queue
        reordered.move(fromOffsets: source, toOffset: destination)
        queue = reordered
        originalQueue = reordered
        if let currentIdentity {
            currentIndex = reordered.firstIndex {
                $0.identityKey == currentIdentity
            }
        }
        invalidatePrefetchCache()
        prefetchUpcomingTracks()
    }

    func enqueue(_ track: Track) {
        guard !queue.contains(where: { $0.identityKey == track.identityKey }) else { return }
        if currentTrack == nil || queue.isEmpty {
            play(track, in: [track])
            return
        }
        cancelCrossfade(restoreVolume: true)
        queue.append(track)
        if !originalQueue.contains(where: { $0.identityKey == track.identityKey }) {
            originalQueue.append(track)
        }
        invalidatePrefetchCache()
        prefetchUpcomingTracks()
    }

    func removeFromQueue(at index: Int) {
        guard queue.indices.contains(index), index != currentIndex else { return }
        cancelCrossfade(restoreVolume: true)
        let removed = queue.remove(at: index)
        if let current = currentIndex, index < current {
            currentIndex = current - 1
        }
        originalQueue.removeAll { $0.identityKey == removed.identityKey }
        invalidatePrefetchCache()
        prefetchUpcomingTracks()
    }

    func clearUpcoming() {
        guard let current = currentIndex else { return }
        cancelCrossfade(restoreVolume: true)
        queue = Array(queue.prefix(current + 1))
        let kept = Set(queue.map { $0.identityKey })
        originalQueue.removeAll { !kept.contains($0.identityKey) }
        invalidatePrefetchCache()
        prefetchUpcomingTracks()
    }

    func toggleShuffle() {
        invalidatePrefetchCache()
        cancelCrossfade(restoreVolume: true)
        isShuffled.toggle()
        guard let current = currentTrack else {
            if !isShuffled { queue = originalQueue; currentIndex = nil }
            return
        }

        if isShuffled {
            var shuffled = originalQueue.filter { $0.identityKey != current.identityKey }.shuffled()
            shuffled.insert(current, at: 0)
            queue = shuffled
            currentIndex = 0
        } else {
            queue = originalQueue
            if let index = queue.firstIndex(where: { $0.identityKey == current.identityKey }) {
                currentIndex = index
            } else {
                queue.insert(current, at: 0)
                originalQueue.insert(current, at: 0)
                currentIndex = 0
            }
        }
        prefetchUpcomingTracks()
    }

    func cycleRepeatMode() {
        cancelCrossfade(restoreVolume: true)
        repeatMode = repeatMode.next
        invalidatePrefetchCache()
        prefetchUpcomingTracks()
    }

    /// Re-resolves the current remote track at another available quality.
    func switchCurrentQuality(to quality: AudioQuality) {
        guard let track = currentTrack, track.kind == .remote else { return }
        invalidatePrefetchCache()
        loadAndPlay(track, preferredQuality: quality)
    }

    /// Makes one of the current track's alternate source candidates primary,
    /// preserving the queue position and the remaining candidates.
    func switchCurrentSource(to candidate: TrackCandidate) {
        guard let track = currentTrack, track.kind == .remote else { return }
        let candidates = track.allCandidates
        guard candidates.contains(where: { $0.id == candidate.id }) else { return }
        guard track.primaryCandidate?.id != candidate.id else { return }

        var updated = Track.from(candidate: candidate)
        updated.alternates = candidates.filter { $0.id != candidate.id }
        if let index = currentIndex, queue.indices.contains(index) {
            queue[index] = updated
        }
        if let originalIndex = originalQueue.firstIndex(
            where: { $0.identityKey == updated.identityKey }
        ) {
            originalQueue[originalIndex] = updated
        }
        invalidatePrefetchCache()
        loadAndPlay(updated)
    }

    /// True whenever a sleep timer (minute or end-of-track) is armed.
    var isSleepTimerActive: Bool {
        sleepTimerMode != nil
    }

    /// Stops playback after `minutes` minutes. When `fadeOut` is true the
    /// player fades to silence over the final seconds instead of cutting off.
    func setSleepTimer(minutes: Int, fadeOut: Bool = true) {
        cancelSleepTimer()
        guard minutes > 0 else { return }
        let clampedMinutes = min(minutes, 24 * 60)
        let deadline = Date().addingTimeInterval(TimeInterval(clampedMinutes * 60))
        let mode = SleepTimerMode.minutes(clampedMinutes)
        let token = UUID()
        sleepTimerFadesOut = fadeOut
        sleepTimerToken = token
        sleepTimerMode = mode
        sleepTimerEndDate = deadline
        sleepTimerDescription = mode.title
        let fadeDuration: TimeInterval = fadeOut ? sleepTimerFadeDuration : 0
        let fadeStart = deadline.addingTimeInterval(-fadeDuration)
        sleepTimerTask = Task { @MainActor [weak self] in
            if fadeDuration > 0 {
                // Begin the fade *before* the advertised deadline so that
                // playback is already silent when the timer expires.
                let leadTime = fadeStart.timeIntervalSinceNow
                if leadTime > 0 {
                    do {
                        try await Task.sleep(nanoseconds: UInt64(leadTime * 1_000_000_000))
                    } catch {
                        return
                    }
                }
                guard !Task.isCancelled, let self, self.sleepTimerToken == token else { return }
                self.beginMinuteSleepFade()
            }
            let remaining = deadline.timeIntervalSinceNow
            if remaining > 0 {
                do {
                    try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
                } catch {
                    return
                }
            }
            guard !Task.isCancelled, let self, self.sleepTimerToken == token else { return }
            self.handleSleepTimerDeadline()
        }
    }

    /// Stops playback when the current track reaches its end (after an optional
    /// fade-out over the last seconds). Manually switching tracks cancels it.
    func setSleepTimerForEndOfTrack(fadeOut: Bool = true) {
        cancelSleepTimer()
        guard currentTrack != nil else { return }
        cancelCrossfade(restoreVolume: true)
        sleepTimerFadesOut = fadeOut
        sleepTimerMode = .endOfTrack
        sleepTimerEndDate = nil
        sleepTimerDescription = SleepTimerMode.endOfTrack.title
    }

    func cancelSleepTimer() {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepTimerToken = UUID()
        if activeFadePurpose == .sleepTimerMinutes || activeFadePurpose == .sleepTimerEndOfTrack {
            cancelActiveVolumeFade(restoreVolume: true)
        } else if activeFadePurpose == nil, !isCrossfading {
            // A sleep fade may already have reached silence (end-of-track timer
            // or the final seconds of a minute timer). Restore the volume so
            // cancelling the timer does not leave playback muted.
            player.volume = 1
        }
        clearSleepTimerState()
    }

    func stop() {
        invalidatePrefetchCache()
        loadTask?.cancel()
        loadTask = nil
        loadToken = UUID()
        cancelSleepTimer()
        cancelCrossfade(restoreVolume: true)
        cancelActiveVolumeFade(restoreVolume: false)
        player.volume = 1
        itemCancellables.removeAll()
        player.pause()
        player.replaceCurrentItem(with: nil)
        standbyPlayer.pause()
        standbyPlayer.volume = 1
        standbyPlayer.replaceCurrentItem(with: nil)
        preloadCancellables.removeAll()
        preloadedTrack = nil
        currentDSPContext = nil
        currentTrack = nil
        queue = []
        originalQueue = []
        currentIndex = nil
        isPlaying = false
        isLoading = false
        isBuffering = false
        clock.currentTime = 0
        clock.duration = 0
        activeSourceName = nil
        activeQuality = nil
        artworkImage = nil
        errorMessage = nil
        clearVisualizerLevels()
        updateNowPlayingInfo()
    }

    // MARK: - Loading

    private func startQueueItem(at index: Int) {
        guard queue.indices.contains(index) else { return }
        currentIndex = index
        loadAndPlay(queue[index])
    }

    private func loadAndPlay(
        _ track: Track,
        allowingAudioProcessing: Bool = true,
        preferredQuality: AudioQuality? = nil
    ) {
        cancelCrossfade(restoreVolume: true)
        if activeFadePurpose == .sleepTimerMinutes || activeFadePurpose == .sleepTimerEndOfTrack {
            cancelSleepTimer()
        }
        loadTask?.cancel()
        let token = UUID()
        loadToken = token
        currentLoadAllowsAudioProcessing = allowingAudioProcessing
        failedPreloadIndex = nil
        var cachedTrack: PrefetchedTrack?
        if preferredQuality == nil,
           allowingAudioProcessing,
           let cached = prefetchedTracks[track.id],
           cached.item.status != .failed {
            cachedTrack = cached
        }
        prefetchedTracks.removeValue(forKey: track.id)

        isLoading = true
        isPlaying = false
        isBuffering = false
        errorMessage = nil
        clock.currentTime = 0
        clock.duration = track.duration ?? 0
        activeSourceName = nil
        activeQuality = nil
        artworkImage = nil
        currentTrack = track

        player.pause()
        player.volume = 1
        itemCancellables.removeAll()
        player.replaceCurrentItem(with: nil)
        currentDSPContext = nil
        updateNowPlayingInfo()

        loadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let resolved: ResolvedPlayback
                let prepared: (item: AVPlayerItem, context: AudioDSPContext?)
                if let cachedTrack {
                    resolved = cachedTrack.resolved
                    prepared = (cachedTrack.item, cachedTrack.dspContext)
                } else {
                    resolved = try await self.resolver.resolve(
                        track: track,
                        preferredQuality: preferredQuality
                            ?? self.settings.settings.preferredQuality
                    )
                    try Task.checkCancellation()
                    guard self.loadToken == token else { return }
                    prepared = await self.makePlayerItem(
                        for: resolved,
                        allowingAudioProcessing: allowingAudioProcessing
                    )
                }
                try Task.checkCancellation()
                guard self.loadToken == token else { return }
                self.beginPlayback(
                    track: track,
                    resolved: resolved,
                    item: prepared.item,
                    dspContext: prepared.context
                )
            } catch is CancellationError {
                // A newer load superseded this one.
            } catch {
                guard self.loadToken == token else { return }
                self.cancelCrossfade(restoreVolume: true)
                if self.activeFadePurpose == .sleepTimerMinutes || self.sleepTimerMode == .endOfTrack {
                    self.cancelSleepTimer()
                }
                self.currentDSPContext = nil
                self.player.volume = 1
                self.isLoading = false
                self.isPlaying = false
                self.isBuffering = false
                self.errorMessage = error.localizedDescription
                self.updateNowPlayingInfo()
            }
        }
    }

    /// Builds the player item and, when possible, attaches an audio tap based
    /// audio mix. Audio tracks are loaded asynchronously because the mix must
    /// reference a concrete `AVAssetTrack`; failures simply leave the item
    /// unprocessed rather than blocking playback.
    private func makePlayerItem(
        for resolved: ResolvedPlayback,
        allowingAudioProcessing: Bool
    ) async -> (item: AVPlayerItem, context: AudioDSPContext?) {
        var options: [String: Any] = [
            AVURLAssetPreferPreciseDurationAndTimingKey: true
        ]
        if !resolved.headers.isEmpty {
            options["AVURLAssetHTTPHeaderFieldsKey"] = resolved.headers
        }
        let asset = AVURLAsset(url: resolved.url, options: options)
        let item = AVPlayerItem(asset: asset)
        guard allowingAudioProcessing else { return (item, nil) }
        do {
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            try Task.checkCancellation()
            guard let audioTrack = audioTracks.first else { return (item, nil) }
            let currentSettings = settings.settings
            let context = AudioDSPContext(
                preset: currentSettings.audioEffect,
                normalizationEnabled: currentSettings.normalizationEnabled,
                visualizerEnabled: currentSettings.visualizerEnabled,
                intensity: Float(currentSettings.audioEffectIntensity)
            )
            guard let tap = AudioTapFactory.makeProcessingTap(context: context) else {
                return (item, nil)
            }
            let inputParameters = AVMutableAudioMixInputParameters(track: audioTrack)
            inputParameters.audioTapProcessor = tap
            let audioMix = AVMutableAudioMix()
            audioMix.inputParameters = [inputParameters]
            item.audioMix = audioMix
            return (item, context)
        } catch {
            // No audio track could be loaded (or the load was cancelled):
            // play without an audio mix rather than failing playback here.
            return (item, nil)
        }
    }

    private func beginPlayback(
        track: Track,
        resolved: ResolvedPlayback,
        item: AVPlayerItem,
        dspContext: AudioDSPContext?
    ) {
        observe(item: item)
        currentDSPContext = dspContext
        if let dspContext {
            let currentSettings = settings.settings
            dspContext.update(
                preset: currentSettings.audioEffect,
                normalizationEnabled: currentSettings.normalizationEnabled,
                visualizerEnabled: currentSettings.visualizerEnabled,
                intensity: Float(currentSettings.audioEffectIntensity)
            )
        }
        player.replaceCurrentItem(with: item)

        activeSourceName = resolved.sourceName
        activeQuality = resolved.quality
        isLoading = true
        isPlaying = true
        if let duration = track.duration, duration > 0 {
            clock.duration = duration
        }
        player.volume = 1
        activateAudioSession()
        player.play()
        library.recordPlayed(track)
        loadArtwork(for: track)
        updateNowPlayingInfo()
        syncVisualizerTimer()
        prefetchUpcomingTracks()
    }

    private func observe(item: AVPlayerItem) {
        item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                Task { @MainActor [weak self] in
                    self?.handleItemStatus(status, item: item)
                }
            }
            .store(in: &itemCancellables)

        NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: item)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.player.currentItem === item else { return }
                    self.handleTrackEnded()
                }
            }
            .store(in: &itemCancellables)

        NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime, object: item)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                Task { @MainActor [weak self] in
                    self?.handleItemFailure(notification)
                }
            }
            .store(in: &itemCancellables)
    }

    private func handleItemStatus(_ status: AVPlayerItem.Status, item: AVPlayerItem) {
        guard player.currentItem === item else { return }
        switch status {
        case .readyToPlay:
            let loadedDuration = item.duration.seconds
            if loadedDuration.isFinite, loadedDuration > 0 {
                clock.duration = loadedDuration
            }
            isLoading = false
            updateNowPlayingInfo()
            prepareNextTrackForCrossfadeIfNeeded()
            maybeStartOverlapCrossfade()
        case .failed:
            if currentLoadAllowsAudioProcessing,
               item.audioMix != nil,
               activeFadePurpose == nil,
               !isCrossfading,
               let track = currentTrack {
                retryLoadWithoutAudioProcessing(track)
                return
            }
            handlePlaybackFailure(item.error?.localizedDescription ?? "音频加载失败，请重试。")
        case .unknown:
            break
        @unknown default:
            break
        }
    }

    private func handleItemFailure(_ notification: Notification) {
        if let item = notification.object as? AVPlayerItem, player.currentItem !== item {
            return
        }
        let message: String
        if let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error {
            message = error.localizedDescription
        } else {
            message = "播放中断，请重试。"
        }
        handlePlaybackFailure(message)
    }

    private func handlePlaybackFailure(_ message: String) {
        cancelCrossfade(restoreVolume: true)
        if sleepTimerMode == .endOfTrack {
            cancelSleepTimer()
        }
        isLoading = false
        isPlaying = false
        isBuffering = false
        errorMessage = message
        currentDSPContext = nil
        player.volume = 1
        player.replaceCurrentItem(with: nil)
        updateNowPlayingInfo()
    }

    /// One-shot safety net for sources where attaching an audio tap makes the
    /// item fail: reload the same track with plain, unprocessed playback.
    private func retryLoadWithoutAudioProcessing(_ track: Track) {
        cancelCrossfade(restoreVolume: true)
        loadAndPlay(track, allowingAudioProcessing: false)
    }

    private func handleTrackEnded() {
        if sleepTimerMode == .endOfTrack {
            stopForSleepTimer(reachedEnd: true)
            return
        }
        if activeFadePurpose == .sleepTimerMinutes {
            stopForSleepTimer(reachedEnd: true)
            return
        }
        if isCrossfading {
            if finishOverlapCrossfade() {
                return
            }
        }
        guard repeatMode != .one else {
            seek(to: 0)
            isPlaying = false
            resume()
            return
        }
        guard !queue.isEmpty, let index = currentIndex else {
            isPlaying = false
            updateNowPlayingInfo()
            return
        }
        if index < queue.count - 1 {
            startQueueItem(at: index + 1)
        } else if repeatMode == .all {
            startQueueItem(at: 0)
        } else {
            isPlaying = false
            clock.currentTime = duration
            updateNowPlayingInfo()
        }
    }

    private func handleTimeUpdate(_ seconds: TimeInterval) {
        guard currentTrack != nil else { return }
        if duration <= 0 {
            let loaded = player.currentItem?.duration.seconds ?? .nan
            if loaded.isFinite, loaded > 0 {
                clock.duration = loaded
            }
        }
        guard seconds.isFinite else { return }
        let upper = duration > 0 ? duration : max(0, seconds)
        clock.currentTime = min(max(0, seconds), upper)

        prepareNextTrackForCrossfadeIfNeeded()
        maybeStartOverlapCrossfade()
        maybeStartEndOfTrackSleepFade()

        let now = Date()
        if now.timeIntervalSince(lastNowPlayingUpdate) >= 1 {
            updateNowPlayingInfo()
        }
    }

    private func loadArtwork(for track: Track) {
        artworkImage = nil
        if let assetName = track.coverAssetName, let image = UIImage(named: assetName) {
            artworkImage = image
            updateNowPlayingInfo()
            return
        }
        if let localCoverFile = track.localCoverFile {
            let localURL = DiskStore.downloadsDirectory.appendingPathComponent(localCoverFile)
            if let image = UIImage(contentsOfFile: localURL.path) {
                artworkImage = image
                updateNowPlayingInfo()
                return
            }
        }
        guard let url = track.coverImageURL else { return }
        let token = loadToken
        Task { @MainActor [weak self] in
            let image = await ImageCache.shared.image(for: url)
            guard let self, let image, self.loadToken == token,
                  self.currentTrack?.identityKey == track.identityKey else { return }
            self.artworkImage = image
            self.updateNowPlayingInfo()
        }
    }

    // MARK: - Now Playing / remote commands

    private func updateNowPlayingInfo() {
        lastNowPlayingUpdate = Date()
        guard let track = currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
            return
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue
        ]
        if !track.album.isEmpty {
            info[MPMediaItemPropertyAlbumTitle] = track.album
        }
        let total = duration > 0 ? duration : (track.duration ?? 0)
        if total > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = total
        }
        if let artworkImage {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: artworkImage.size) { _ in
                artworkImage
            }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }

    // MARK: - Crossfade / volume fades

    /// Manual transport actions cancel an in-flight crossfade. An end-of-track
    /// sleep timer no longer has a "current track" once the user changes it, and
    /// a minute timer that has already started its final fade is also abandoned.
    private func prepareForUserInitiatedTrackChange() {
        cancelCrossfade(restoreVolume: true)
        if sleepTimerMode == .endOfTrack || activeFadePurpose == .sleepTimerMinutes {
            cancelSleepTimer()
        }
    }

    /// Aborts an overlapping crossfade and/or discards a preloaded next track.
    /// `restoreVolume` only restores the active track when both players were
    /// audible; it never disturbs a sleep-timer fade on the active player.
    private func cancelCrossfade(restoreVolume: Bool) {
        crossfadeTask?.cancel()
        crossfadeTask = nil
        crossfadeToken = UUID()
        let wasOverlapping = isCrossfading
        isCrossfading = false
        crossfadeNextIndex = nil
        failedPreloadIndex = nil
        if wasOverlapping {
            standbyPlayer.pause()
            standbyPlayer.volume = 1
            if restoreVolume {
                player.volume = 1
            }
        }
        disposePreload()
    }

    /// Stops and forgets the preloaded next item in the standby player.
    private func disposePreload() {
        preloadTask?.cancel()
        preloadTask = nil
        preloadToken = UUID()
        preloadCancellables.removeAll()
        preloadedTrack = nil
        standbyPlayer.pause()
        standbyPlayer.volume = 1
        standbyPlayer.replaceCurrentItem(with: nil)
    }

    /// Ramps `player.volume` to `target` with a smoothstep curve. The task never
    /// outlives a newer fade or an explicit cancellation.
    @discardableResult
    private func startVolumeFade(
        to target: Float,
        duration: TimeInterval,
        purpose: VolumeFadePurpose,
        completion: (() -> Void)? = nil
    ) -> Bool {
        // Take over from any in-flight fade without jumping the volume.
        cancelActiveVolumeFade(restoreVolume: false)
        let total = max(duration, 0.05)
        let token = UUID()
        volumeFadeToken = token
        activeFadePurpose = purpose
        let startVolume = player.volume
        volumeFadeTask = Task { @MainActor [weak self] in
            let startTime = Date()
            while true {
                guard let self, !Task.isCancelled, self.volumeFadeToken == token else { return }
                let elapsed = Date().timeIntervalSince(startTime)
                let progress = min(max(elapsed / total, 0), 1)
                let eased = Float(progress * progress * (3 - 2 * progress))
                self.player.volume = startVolume + (target - startVolume) * eased
                if progress >= 1 { break }
                do {
                    try await Task.sleep(nanoseconds: 33_000_000)
                } catch {
                    return
                }
            }
            guard let self, !Task.isCancelled, self.volumeFadeToken == token else { return }
            self.activeFadePurpose = nil
            self.volumeFadeTask = nil
            completion?()
        }
        return true
    }

    private func cancelActiveVolumeFade(restoreVolume: Bool) {
        let hadActiveFade = activeFadePurpose != nil || volumeFadeTask != nil
        volumeFadeTask?.cancel()
        volumeFadeTask = nil
        volumeFadeToken = UUID()
        activeFadePurpose = nil
        if hadActiveFade, restoreVolume {
            player.volume = 1
        }
    }

    /// Crossfade length clamped to the configured range and to half the current
    /// track, so short tracks never start a fade at t = 0.
    private func effectiveCrossfadeDuration() -> TimeInterval {
        let requested = settings.settings.crossfadeSeconds
        guard requested > 0, duration > 0 else { return 0 }
        let clamped = max(minimumCrossfadeDuration, min(requested, maximumCrossfadeDuration))
        let capped = min(clamped, duration * 0.5)
        return capped >= 0.25 ? capped : 0
    }

    private func automaticNextIndex(after index: Int) -> Int? {
        guard queue.indices.contains(index), repeatMode != .one else { return nil }
        if index < queue.count - 1 { return index + 1 }
        if repeatMode == .all { return 0 }
        return nil
    }

    /// True when the preloaded item and queue slot still match the current
    /// playback context and crossfade is still enabled.
    private func canActivatePreload(index: Int, track: Track) -> Bool {
        guard settings.settings.crossfadeEnabled else { return false }
        guard isPlaying, !isLoading, !isCrossfading else { return false }
        guard activeFadePurpose == nil, sleepTimerMode != .endOfTrack else { return false }
        guard let currentIndex, queue.indices.contains(index) else { return false }
        guard automaticNextIndex(after: currentIndex) == index else { return false }
        guard queue[index].identityKey == track.identityKey else { return false }
        return true
    }

    /// Drops all prepared lookahead items. Used when the queue, source,
    /// quality or audio settings change.
    private func invalidatePrefetchCache() {
        prefetchTask?.cancel()
        prefetchTask = nil
        prefetchToken = UUID()
        prefetchUpcomingIDs = []
        prefetchedTracks.removeAll()
    }

    /// Keeps the next three queue items resolved, validated and prepared. The
    /// cache is pruned whenever the upcoming set changes, so it never grows
    /// beyond the configured lookahead.
    private func prefetchUpcomingTracks() {
        guard let index = currentIndex,
              queue.indices.contains(index) else {
            invalidatePrefetchCache()
            return
        }

        var upcoming: [Track] = []
        var cursor = index
        for _ in 0..<prefetchLookahead {
            guard let next = automaticNextIndex(after: cursor),
                  queue.indices.contains(next),
                  next != index,
                  !upcoming.contains(where: { $0.id == queue[next].id }) else {
                break
            }
            upcoming.append(queue[next])
            cursor = next
        }

        let ids = upcoming.map(\.id)
        prefetchedTracks = prefetchedTracks.filter { ids.contains($0.key) }
        prefetchUpcomingIDs = ids
        prefetchTask?.cancel()
        prefetchTask = nil
        prefetchToken = UUID()

        let missing = upcoming.filter { prefetchedTracks[$0.id] == nil }
        guard !missing.isEmpty else { return }

        let token = prefetchToken
        prefetchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for track in missing {
                if Task.isCancelled || self.prefetchToken != token { break }
                do {
                    let resolved = try await self.resolver.resolve(
                        track: track,
                        preferredQuality: self.settings.settings.preferredQuality
                    )
                    try Task.checkCancellation()
                    guard self.prefetchToken == token,
                          self.prefetchUpcomingIDs.contains(track.id) else {
                        break
                    }
                    let prepared = await self.makePlayerItem(
                        for: resolved,
                        allowingAudioProcessing: true
                    )
                    try Task.checkCancellation()
                    guard self.prefetchToken == token,
                          self.prefetchUpcomingIDs.contains(track.id) else {
                        break
                    }
                    if let context = prepared.context {
                        let current = self.settings.settings
                        context.update(
                            preset: current.audioEffect,
                            normalizationEnabled: current.normalizationEnabled,
                            visualizerEnabled: current.visualizerEnabled,
                            intensity: Float(current.audioEffectIntensity)
                        )
                    }
                    self.prefetchedTracks[track.id] = PrefetchedTrack(
                        track: track,
                        resolved: resolved,
                        item: prepared.item,
                        dspContext: prepared.context
                    )
                } catch is CancellationError {
                    break
                } catch {
                    // A failed lookahead item is resolved normally when it is
                    // actually selected.
                    continue
                }
            }
            if self.prefetchToken == token {
                self.prefetchTask = nil
            }
        }
    }

    /// Resolves and loads the next queue item into `standbyPlayer`, so the
    /// overlapping crossfade can begin without waiting for network/asset setup.
    private func prepareNextTrackForCrossfadeIfNeeded() {
        guard settings.settings.crossfadeEnabled else { return }
        guard isPlaying, !isLoading, !isCrossfading else { return }
        guard activeFadePurpose == nil, sleepTimerMode != .endOfTrack else { return }
        guard let index = currentIndex, duration > 0 else { return }
        guard let nextIndex = automaticNextIndex(after: index) else { return }
        guard queue.indices.contains(nextIndex) else { return }
        if failedPreloadIndex == nextIndex { return }

        if let preloadedTrack {
            if preloadedTrack.index == nextIndex, preloadedTrack.token == preloadToken {
                return
            }
            disposePreload()
        }
        if preloadTask != nil { return }

        let nextTrack = queue[nextIndex]
        let token = UUID()
        preloadToken = token
        preloadCancellables.removeAll()
        preloadedTrack = nil
        failedPreloadIndex = nil
        preloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let resolved = try await self.resolver.resolve(
                    track: nextTrack,
                    preferredQuality: self.settings.settings.preferredQuality
                )
                try Task.checkCancellation()
                guard self.preloadToken == token else { return }
                guard self.canActivatePreload(index: nextIndex, track: nextTrack) else {
                    self.preloadTask = nil
                    return
                }
                let prepared = await self.makePlayerItem(
                    for: resolved,
                    allowingAudioProcessing: true
                )
                try Task.checkCancellation()
                guard self.preloadToken == token else { return }
                guard self.canActivatePreload(index: nextIndex, track: nextTrack) else {
                    self.preloadTask = nil
                    return
                }
                if let context = prepared.context {
                    let currentSettings = self.settings.settings
                    context.update(
                        preset: currentSettings.audioEffect,
                        normalizationEnabled: currentSettings.normalizationEnabled,
                        visualizerEnabled: currentSettings.visualizerEnabled,
                        intensity: Float(currentSettings.audioEffectIntensity)
                    )
                }
                self.standbyPlayer.pause()
                self.standbyPlayer.volume = 1
                self.standbyPlayer.replaceCurrentItem(with: prepared.item)
                self.preloadCancellables.removeAll()
                self.preloadedTrack = PreloadedTrack(
                    token: token,
                    index: nextIndex,
                    track: nextTrack,
                    resolved: resolved,
                    item: prepared.item,
                    dspContext: prepared.context,
                    isReady: prepared.item.status == .readyToPlay
                )
                self.observePreloadItem(prepared.item, token: token)
                self.preloadTask = nil
                self.maybeStartOverlapCrossfade()
            } catch is CancellationError {
                // A newer transition superseded this preload.
                if self.preloadToken == token {
                    self.preloadTask = nil
                }
            } catch {
                guard self.preloadToken == token else { return }
                self.preloadTask = nil
                self.disposePreload()
                self.failedPreloadIndex = nextIndex
            }
        }
    }

    private func observePreloadItem(_ item: AVPlayerItem, token: UUID) {
        item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                Task { @MainActor [weak self] in
                    self?.handlePreloadItemStatus(status, item: item, token: token)
                }
            }
            .store(in: &preloadCancellables)

        NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime, object: item)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handlePreloadItemFailure(item: item, token: token)
                }
            }
            .store(in: &preloadCancellables)
    }

    private func handlePreloadItemStatus(_ status: AVPlayerItem.Status, item: AVPlayerItem, token: UUID) {
        guard token == preloadToken, let preload = preloadedTrack, preload.item === item else { return }
        switch status {
        case .readyToPlay:
            preloadedTrack?.isReady = true
            maybeStartOverlapCrossfade()
        case .failed:
            failPreload(item: item, token: token)
        case .unknown:
            break
        @unknown default:
            break
        }
    }

    private func handlePreloadItemFailure(item: AVPlayerItem, token: UUID) {
        failPreload(item: item, token: token)
    }

    /// A failed preload is discarded and not retried for the same queue slot.
    /// If both tracks were already overlapping, the current track is restored
    /// to full volume and keeps playing.
    private func failPreload(item: AVPlayerItem, token: UUID) {
        guard token == preloadToken,
              let preload = preloadedTrack,
              preload.item === item else { return }
        let failedIndex = preload.index
        cancelCrossfade(restoreVolume: true)
        failedPreloadIndex = failedIndex
    }

    /// Starts the overlap once the current track is inside the crossfade window
    /// and the preloaded incoming item is ready.
    private func maybeStartOverlapCrossfade() {
        guard settings.settings.crossfadeEnabled else { return }
        guard isPlaying, !isLoading, !isCrossfading else { return }
        guard activeFadePurpose == nil, sleepTimerMode != .endOfTrack else { return }
        guard duration > 0, currentTime < duration, let index = currentIndex else { return }
        let fadeDuration = effectiveCrossfadeDuration()
        guard fadeDuration > 0 else { return }
        let remaining = duration - currentTime
        guard remaining > 0, remaining <= fadeDuration + 0.05 else { return }
        guard let nextIndex = automaticNextIndex(after: index),
              let incoming = preloadedTrack,
              incoming.index == nextIndex,
              incoming.token == preloadToken,
              incoming.isReady,
              incoming.item.status == .readyToPlay,
              standbyPlayer.currentItem === incoming.item,
              queue.indices.contains(nextIndex),
              queue[nextIndex].identityKey == incoming.track.identityKey else {
            return
        }

        isCrossfading = true
        crossfadeNextIndex = nextIndex
        let fadeOutDuration = max(remaining, 0.05)
        standbyPlayer.volume = 0
        standbyPlayer.play()
        let token = UUID()
        crossfadeToken = token
        crossfadeTask = Task { @MainActor [weak self] in
            let startTime = Date()
            while true {
                guard let self, !Task.isCancelled, self.crossfadeToken == token else { return }
                let elapsed = Date().timeIntervalSince(startTime)
                let progress = min(max(elapsed / fadeOutDuration, 0), 1)
                let eased = Float(progress * progress * (3 - 2 * progress))
                self.player.volume = 1 - eased
                self.standbyPlayer.volume = eased
                if progress >= 1 { break }
                do {
                    try await Task.sleep(nanoseconds: 33_000_000)
                } catch {
                    return
                }
            }
            guard let self, !Task.isCancelled, self.crossfadeToken == token else { return }
            self.finishOverlapCrossfade()
        }
    }

    /// Makes the preloaded player the active one and retires the outgoing
    /// player. Returns `false` (after cancelling the transition) when the
    /// incoming item is no longer usable.
    @discardableResult
    private func finishOverlapCrossfade() -> Bool {
        guard isCrossfading,
              let incoming = preloadedTrack,
              let nextIndex = crossfadeNextIndex,
              incoming.index == nextIndex,
              incoming.token == preloadToken,
              standbyPlayer.currentItem === incoming.item,
              incoming.item.status == .readyToPlay,
              queue.indices.contains(nextIndex),
              queue[nextIndex].identityKey == incoming.track.identityKey else {
            cancelCrossfade(restoreVolume: true)
            return false
        }

        // Stop the ramp (this may be the task that is running right now).
        crossfadeTask?.cancel()
        crossfadeTask = nil
        crossfadeToken = UUID()
        isCrossfading = false
        crossfadeNextIndex = nil
        preloadCancellables.removeAll()
        preloadTask?.cancel()
        preloadTask = nil
        preloadedTrack = nil
        preloadToken = UUID()
        failedPreloadIndex = nil

        // `standbyPlayer` is already playing the incoming item.
        let outgoingPlayer = player
        let incomingPlayer = standbyPlayer
        player = incomingPlayer
        standbyPlayer = outgoingPlayer

        outgoingPlayer.pause()
        outgoingPlayer.volume = 1
        outgoingPlayer.replaceCurrentItem(with: nil)

        itemCancellables.removeAll()
        observe(item: incoming.item)

        currentIndex = nextIndex
        currentTrack = incoming.track
        activeSourceName = incoming.resolved.sourceName
        activeQuality = incoming.resolved.quality
        currentDSPContext = incoming.dspContext
        if let context = currentDSPContext {
            let currentSettings = settings.settings
            context.update(
                preset: currentSettings.audioEffect,
                normalizationEnabled: currentSettings.normalizationEnabled,
                visualizerEnabled: currentSettings.visualizerEnabled,
                intensity: Float(currentSettings.audioEffectIntensity)
            )
        }
        currentLoadAllowsAudioProcessing = true
        isLoading = false
        isPlaying = true
        errorMessage = nil

        let loadedDuration = incoming.item.duration.seconds
        if loadedDuration.isFinite, loadedDuration > 0 {
            clock.duration = loadedDuration
        } else {
            clock.duration = incoming.track.duration ?? 0
        }
        let incomingTime = player.currentTime().seconds
        if incomingTime.isFinite, incomingTime >= 0 {
            let upper = duration > 0 ? duration : incomingTime
            clock.currentTime = min(incomingTime, upper)
        } else {
            clock.currentTime = 0
        }
        isBuffering = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        player.volume = 1
        player.play()

        loadToken = UUID()
        loadTask = nil
        library.recordPlayed(incoming.track)
        loadArtwork(for: incoming.track)
        updateNowPlayingInfo()
        syncVisualizerTimer()
        prefetchUpcomingTracks()
        prepareNextTrackForCrossfadeIfNeeded()
        return true
    }

    // MARK: - Sleep timer

    private func maybeStartEndOfTrackSleepFade() {
        guard sleepTimerMode == .endOfTrack, sleepTimerFadesOut, isPlaying else { return }
        guard activeFadePurpose == nil, duration > 0 else { return }
        let remaining = duration - currentTime
        guard remaining > 0, remaining <= sleepTimerFadeDuration else { return }
        cancelCrossfade(restoreVolume: true)
        startVolumeFade(to: 0, duration: max(remaining, 0.05), purpose: .sleepTimerEndOfTrack)
    }

    /// Starts the minute timer's leading fade so the player is silent by the
    /// time the advertised deadline arrives.
    private func beginMinuteSleepFade() {
        guard sleepTimerMode?.isMinuteTimer == true, isPlaying else { return }
        cancelCrossfade(restoreVolume: true)
        guard activeFadePurpose == nil else { return }
        let remaining = sleepTimerEndDate?.timeIntervalSinceNow ?? sleepTimerFadeDuration
        guard remaining > 0.1 else { return }
        startVolumeFade(
            to: 0,
            duration: min(sleepTimerFadeDuration, remaining),
            purpose: .sleepTimerMinutes
        )
    }

    private func handleSleepTimerDeadline() {
        sleepTimerTask = nil
        guard sleepTimerMode?.isMinuteTimer == true else {
            clearSleepTimerState()
            return
        }
        guard isPlaying else {
            if isLoading {
                // The deadline landed in the gap between tracks (or while the
                // next item was still loading): abandon that load so playback
                // cannot start after the timer has expired.
                loadTask?.cancel()
                loadTask = nil
                loadToken = UUID()
                cancelCrossfade(restoreVolume: true)
                cancelActiveVolumeFade(restoreVolume: false)
                player.volume = 1
                player.replaceCurrentItem(with: nil)
                currentDSPContext = nil
                isLoading = false
                isBuffering = false
                updateNowPlayingInfo()
            }
            cancelCrossfade(restoreVolume: false)
            // The user may have paused during the lead-in fade. Do not leave
            // the muted player at volume 0 after the timer expires.
            cancelActiveVolumeFade(restoreVolume: true)
            player.volume = 1
            clearSleepTimerState()
            return
        }
        stopForSleepTimer(reachedEnd: false)
    }

    private func stopForSleepTimer(reachedEnd: Bool) {
        cancelCrossfade(restoreVolume: false)
        cancelActiveVolumeFade(restoreVolume: false)
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepTimerToken = UUID()
        player.pause()
        isPlaying = false
        player.volume = 1
        if reachedEnd, duration > 0 {
            clock.currentTime = duration
        }
        clearSleepTimerState()
        updateNowPlayingInfo()
    }

    private func clearSleepTimerState() {
        if sleepTimerMode != nil { sleepTimerMode = nil }
        if sleepTimerEndDate != nil { sleepTimerEndDate = nil }
        if sleepTimerDescription != nil { sleepTimerDescription = nil }
    }

    private func handleInterruption(_ notification: Notification) {
        guard let info = notification.userInfo,
              let rawType = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }

        switch type {
        case .began:
            wasPlayingBeforeInterruption = isPlaying
            if isPlaying {
                pause()
            }
        case .ended:
            let optionsRaw = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
            if options.contains(.shouldResume), wasPlayingBeforeInterruption {
                resume()
            }
            wasPlayingBeforeInterruption = false
        @unknown default:
            break
        }
    }

    private func handleRouteChange(_ notification: Notification) {
        guard let info = notification.userInfo,
              let rawReason = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason),
              reason == .oldDeviceUnavailable else { return }
        pause()
    }
}
