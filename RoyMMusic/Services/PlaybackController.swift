import Foundation
import AVFoundation
import Combine
import MediaPlayer
import MediaToolbox
import UIKit
import os

private let playbackStateFileName = "playback-state.json"

/// Sleep-timer selection surfaced to the UI.
enum SleepTimerMode: Equatable, Sendable {
    case minutes(Int)
    case endOfTrack

    var title: String {
        switch self {
        case .minutes(let minutes):
            return String(localized: "\(minutes) 分钟后停止播放")
        case .endOfTrack:
            return String(localized: "本曲结束后停止播放")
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

/// Encodes and writes playback-state JSON off the main actor on one serial
/// utility queue. Bursty seek/pause/timeline saves are coalesced to the latest
/// snapshot, and a clear always supersedes an older queued snapshot, so a late
/// write can never resurrect cleared state.
private final class PlaybackStateWriter: @unchecked Sendable {
    private let queue = DispatchQueue(
        label: "com.roym.music.playback-state-writer",
        qos: .utility
    )
    private let fileName: String
    private let lock = NSLock()
    private var pendingSnapshot: PlaybackStateSnapshot?
    private var pendingClear = false
    private var isDrainScheduled = false

    init(fileName: String) {
        self.fileName = fileName
    }

    func save(_ snapshot: PlaybackStateSnapshot) {
        lock.lock()
        pendingSnapshot = snapshot
        pendingClear = false
        let shouldSchedule = !isDrainScheduled
        if shouldSchedule { isDrainScheduled = true }
        lock.unlock()
        if shouldSchedule { scheduleDrain() }
    }

    func clear() {
        lock.lock()
        pendingSnapshot = nil
        pendingClear = true
        let shouldSchedule = !isDrainScheduled
        if shouldSchedule { isDrainScheduled = true }
        lock.unlock()
        if shouldSchedule { scheduleDrain() }
    }

    /// Waits until the queue has applied every pending snapshot/clear. Only the
    /// background/termination path uses this; encoding still runs on the utility
    /// queue and the main thread merely waits for the final small write.
    func flush() {
        queue.sync {}
    }

    private func scheduleDrain() {
        queue.async { [self] in
            drain()
        }
    }

    private func drain() {
        while true {
            lock.lock()
            let snapshot = pendingSnapshot
            let shouldClear = pendingClear
            pendingSnapshot = nil
            pendingClear = false
            if snapshot == nil && !shouldClear {
                isDrainScheduled = false
                lock.unlock()
                return
            }
            lock.unlock()

            if let snapshot {
                DiskStore.save(snapshot, to: fileName)
            } else {
                DiskStore.remove(fileName)
            }
        }
    }
}

@MainActor
final class PlaybackController: ObservableObject {
    private let performanceSignposter = OSSignposter(
        subsystem: "com.roym.music",
        category: "Playback"
    )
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
    /// Lookahead cache status keyed by `Track.id`, for the next three queue
    /// items. Views can render a compact prepared/failed badge.
    @Published private(set) var prefetchStates: [String: PlaybackCacheState] = [:]
    /// State of the immediate previous queue item's lookahead cache.
    @Published private(set) var previousPrefetchState: PlaybackCacheState?
    @Published private(set) var previousPrefetchTrackID: String?
    /// True after a session was restored from disk and until playback starts.
    @Published private(set) var isRestoredSession = false

    /// Queue item IDs whose lookahead item finished resolving/preparing.
    var readyPrefetchTrackIDs: Set<String> {
        Set(prefetchStates.filter { $0.value == .ready }.keys)
    }

    /// True when the immediate previous queue item is prepared for instant
    /// manual/wrapped previous playback.
    var isPreviousTrackReady: Bool {
        previousPrefetchState == PlaybackCacheState.ready
    }

    /// High-frequency playback values live in dedicated small stores so views
    /// that only need track/queue state are not invalidated every tick.
    let clock = PlaybackClock()

    var currentTime: TimeInterval { clock.currentTime }
    var duration: TimeInterval { clock.duration }

    private var player = AVPlayer()
    private var standbyPlayer = AVPlayer()
    private let resolver: MediaResolver
    private let library: LibraryStore
    private let settings: SettingsStore
    private var originalQueue: [Track] = []
    private var loadTask: Task<Void, Never>?
    private var loadToken = UUID()
    /// Fails a stuck AVPlayerItem load so the user never stays on
    /// "正在解析播放地址…" forever; auto source fallback then runs.
    private var loadingWatchdogTask: Task<Void, Never>?
    private var timeObservers: [Any] = []
    private var itemCancellables: Set<AnyCancellable> = []
    private var playerCancellables: Set<AnyCancellable> = []
    private var preloadCancellables: Set<AnyCancellable> = []
    private var artworkImage: UIImage?
    /// Reused Now Playing artwork wrapper; recreated only when the cover image
    /// changes instead of on every timeline-driven metadata refresh.
    private var nowPlayingArtwork: MPMediaItemArtwork?
    private var nowPlayingArtworkImage: UIImage?
    private var lastNowPlayingUpdate = Date.distantPast
    private let nowPlayingUpdateInterval: TimeInterval = 2
    private var wasPlayingBeforeInterruption = false
    private let sleepTimerFadeDuration: TimeInterval = 5
    private let minimumCrossfadeDuration: TimeInterval = 0.5
    private let maximumCrossfadeDuration: TimeInterval = 12

    // Audio processing
    private var currentDSPContext: AudioDSPContext?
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

    // Prepared upcoming items: the next three queue tracks, plus the immediate
    // previous track so going back does not need network resolution.
    private var prefetchedTracks: [String: PrefetchedTrack] = [:]
    private var prefetchTask: Task<Void, Never>?
    private var prefetchToken = UUID()
    private var prefetchUpcomingIDs: [String] = []
    private let prefetchLookahead = 3
    private var previousCachedTrack: PrefetchedTrack?
    private var previousPrefetchTask: Task<Void, Never>?
    private var previousPrefetchToken = UUID()
    private var previousPrefetchTargetID: String?
    private var lastAudioSettings: AppSettings?
    /// Cached crossfade settings so the 4Hz timeline callback does not copy the
    /// whole `AppSettings` value or branch into crossfade work when disabled.
    private var crossfadeEnabled = false
    private var crossfadeSeconds: TimeInterval = 0

    // Session persistence, resume-on-play and per-song source/quality policy.
    private let playbackStateWriter = PlaybackStateWriter(
        fileName: playbackStateFileName
    )
    private let preferences = PlaybackPreferenceStore()
    private let registry: SourceRegistry?
    /// Candidate IDs already attempted for the current track during the active
    /// load. AVPlayer-level failures use this to advance to another source
    /// without retrying a source that already failed; fresh loads reset it.
    private var triedSourceCandidateIDs: Set<String> = []
    /// Number of automatic source fallbacks started for the current track load.
    private var automaticSourceFallbacks = 0
    private let maximumAutomaticSourceFallbacks = 4
    private var pendingResumePosition: TimeInterval?
    private var lastPlaybackStateSave = Date.distantPast
    private let playbackStateSaveInterval: TimeInterval = 5

    // Overlapping crossfade state: both players are audible while these are set.
    private var isCrossfading = false
    private var crossfadeNextIndex: Int?
    private var crossfadeTask: Task<Void, Never>?
    private var crossfadeToken = UUID()

    // Sleep timer state
    private var sleepTimerTask: Task<Void, Never>?
    private var sleepTimerToken = UUID()
    private var sleepTimerFadesOut = true

    private static let uiTestsFreezePlaybackClock =
        ProcessInfo.processInfo.arguments.contains("-uiTestsFreezePlaybackClockUI")

    init(
        resolver: MediaResolver,
        library: LibraryStore,
        settings: SettingsStore,
        registry: SourceRegistry? = nil
    ) {
        self.resolver = resolver
        self.library = library
        self.settings = settings
        self.registry = registry
        crossfadeEnabled = settings.settings.crossfadeEnabled
        crossfadeSeconds = settings.settings.crossfadeSeconds
        configureAudioSession()
        configureRemoteCommands()
        observePlayer()
        observeSettings()
        observePreferences()
        restorePlaybackState()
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
        settings.settings.applyCurrentAudioRouteProfile()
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
            // The observer already delivers on the main queue, so run the
            // update synchronously instead of allocating a main-actor Task on
            // every 0.25s tick (including ticks from the inactive player).
            MainActor.assumeIsolated {
                guard let self, let observed = observedPlayer,
                      self.player === observed else { return }
                guard !Self.uiTestsFreezePlaybackClock else { return }
                self.handleTimeUpdate(time.seconds)
            }
        }
        timeObservers.append(observer)

        observedPlayer.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak observedPlayer] status in
                MainActor.assumeIsolated {
                    guard let self, let observed = observedPlayer,
                          self.player === observed else { return }
                    let buffering = status == .waitingToPlayAtSpecifiedRate
                    // AVPlayer can re-report the same status; only publish real
                    // changes so the player header and mini player do not
                    // invalidate for a no-op.
                    if self.isBuffering != buffering {
                        self.isBuffering = buffering
                    }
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

    private func observePreferences() {
        preferences.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.objectWillChange.send()
                }
            }
            .store(in: &playerCancellables)

        // Persist when the app leaves the foreground. The final write still runs
        // on the writer queue; the main thread only waits so suspension cannot
        // drop the last snapshot.
        for name in [UIApplication.didEnterBackgroundNotification, UIApplication.willTerminateNotification] {
            NotificationCenter.default.publisher(for: name)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.persistPlaybackState()
                        self.playbackStateWriter.flush()
                    }
                }
                .store(in: &playerCancellables)
        }
    }

    private func applySettings(_ newSettings: AppSettings) {
        let previous = lastAudioSettings
        let audioChanged = previous == nil
            || previous?.preferredQuality != newSettings.preferredQuality
            || previous?.audioEffect != newSettings.audioEffect
            || previous?.audioEffectIntensity != newSettings.audioEffectIntensity
            || previous?.audioWorkbenchValues != newSettings.audioWorkbenchValues
            || previous?.audioWorkbenchBypassed != newSettings.audioWorkbenchBypassed
            || previous?.normalizationEnabled != newSettings.normalizationEnabled
        lastAudioSettings = newSettings
        crossfadeEnabled = newSettings.crossfadeEnabled
        crossfadeSeconds = newSettings.crossfadeSeconds

        currentDSPContext?.update(settings: newSettings)
        preloadedTrack?.dspContext?.update(settings: newSettings)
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

        // Promote each song's saved source candidate so the queue and the
        // rebuilt prefetch cache agree on which source will be used.
        unique = unique.map { preferences.applyingSourcePreference(to: $0) }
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
        persistPlaybackState()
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
        persistPlaybackState()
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
        if player.currentItem == nil {
            // A restored (or failed) session has no player item yet; remember
            // the new position so the next play starts here.
            clock.currentTime = clamped
            updateNowPlayingInfo()
            persistPlaybackState()
            return
        }
        player.seek(
            to: CMTime(seconds: clamped, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
        clock.currentTime = clamped
        updateNowPlayingInfo()
        persistPlaybackState()
    }

    func jump(toQueueIndex index: Int) {
        guard queue.indices.contains(index) else { return }
        prepareForUserInitiatedTrackChange()
        startQueueItem(at: index)
    }

    /// Adds a song to the queue only if it isn't already queued.
    func playNext(_ track: Track) {
        let preferredTrack = preferences.applyingSourcePreference(to: track)
        guard !queue.contains(where: { $0.identityKey == preferredTrack.identityKey }) else { return }
        if queue.isEmpty || currentTrack == nil {
            play(preferredTrack, in: [preferredTrack])
            return
        }
        cancelCrossfade(restoreVolume: true)
        if let index = currentIndex, index < queue.count {
            queue.insert(preferredTrack, at: index + 1)
        } else {
            queue.append(preferredTrack)
        }
        if !originalQueue.contains(where: { $0.identityKey == preferredTrack.identityKey }) {
            if let current = currentTrack,
               let originalIndex = originalQueue.firstIndex(where: { $0.identityKey == current.identityKey }) {
                originalQueue.insert(preferredTrack, at: min(originalIndex + 1, originalQueue.count))
            } else {
                originalQueue.append(preferredTrack)
            }
        }
        invalidatePrefetchCache()
        persistPlaybackState()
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
        persistPlaybackState()
        prefetchUpcomingTracks()
    }

    func enqueue(_ track: Track) {
        let preferredTrack = preferences.applyingSourcePreference(to: track)
        guard !queue.contains(where: { $0.identityKey == preferredTrack.identityKey }) else { return }
        if currentTrack == nil || queue.isEmpty {
            play(preferredTrack, in: [preferredTrack])
            return
        }
        cancelCrossfade(restoreVolume: true)
        queue.append(preferredTrack)
        if !originalQueue.contains(where: { $0.identityKey == preferredTrack.identityKey }) {
            originalQueue.append(preferredTrack)
        }
        invalidatePrefetchCache()
        persistPlaybackState()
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
        persistPlaybackState()
        prefetchUpcomingTracks()
    }

    func clearUpcoming() {
        guard let current = currentIndex else { return }
        cancelCrossfade(restoreVolume: true)
        queue = Array(queue.prefix(current + 1))
        let kept = Set(queue.map { $0.identityKey })
        originalQueue.removeAll { !kept.contains($0.identityKey) }
        invalidatePrefetchCache()
        persistPlaybackState()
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
        persistPlaybackState()
        prefetchUpcomingTracks()
    }

    func cycleRepeatMode() {
        cancelCrossfade(restoreVolume: true)
        repeatMode = repeatMode.next
        invalidatePrefetchCache()
        persistPlaybackState()
        prefetchUpcomingTracks()
    }

    /// Re-resolves the current remote track at another available quality.
    func switchCurrentQuality(to quality: AudioQuality) {
        guard let track = currentTrack, track.kind == .remote else { return }
        preferences.setQuality(identityKey: track.identityKey, quality: quality)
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

        preferences.setSource(
            identityKey: track.identityKey,
            candidate: candidate,
            sourceName: displayName(for: candidate, track: track)
        )
        // Keep the song identity (title/artist/album) and queue position even
        // when the chosen candidate comes from a different source or a
        // synthesized chart-track search result.
        let updated = promotedTrack(track, candidate: candidate)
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

    // MARK: - Per-song source/quality policy

    /// The saved source/quality choice for a song, or nil when it is automatic.
    func savedPreference(for track: Track) -> SongPlaybackPreference? {
        preferences.preference(for: track.identityKey)
    }

    /// The candidate selected by the saved source choice, if any.
    func savedSourceCandidate(for track: Track) -> TrackCandidate? {
        preferences.matchingCandidate(for: track)
    }

    /// The quality chosen for this song, if any. Nil keeps the global setting.
    func savedQuality(for track: Track) -> AudioQuality? {
        preferences.quality(for: track.identityKey)
    }

    /// Latest successful resolution observation for a song (source name,
    /// resolved quality and latency), when available.
    func recentResolution(for track: Track) -> PlaybackResolutionStats? {
        preferences.stats(for: track.identityKey)
    }

    /// Every candidate source with names, available quality range, current and
    /// saved markers and the most recent latency for the active source.
    func sourceOptions(for track: Track) -> [PlaybackSourceOption] {
        let preference = preferences.preference(for: track.identityKey)
        let stats = preferences.stats(for: track.identityKey)
        let primaryID = track.primaryCandidate?.id
        // "Current" means the source that actually produced the active stream
        // when one is playing (automatic routing may pick a non-primary
        // candidate), otherwise the track's primary candidate.
        let activeName = activeSourceName
        let activeIDs = activeName.map { name in
            track.allCandidates
                .filter { displayName(for: $0, track: track) == name }
                .map(\.id)
        } ?? []
        let currentID = activeIDs.first ?? primaryID
        return track.allCandidates.map { candidate in
            let name = displayName(for: candidate, track: track)
            var qualities = candidate.qualities
            if qualities.isEmpty, let payload = candidate.lx {
                qualities = registry?.lxSources?.qualities(for: payload.platform) ?? []
            }
            if qualities.isEmpty, let payload = candidate.musicFree {
                qualities = registry?.musicFreeSources?.qualities(for: payload) ?? []
            }
            if qualities.isEmpty { qualities = track.qualities }
            let isSaved = preference?.sourceID == candidate.sourceID
                && (preference?.candidateID == nil || preference?.candidateID == candidate.id)
            let latency = stats?.sourceName == name ? stats?.latencyMs : nil
            return PlaybackSourceOption(
                id: candidate.id,
                candidate: candidate,
                sourceID: candidate.sourceID,
                sourceName: name,
                qualities: qualities.sorted(by: >),
                isCurrent: candidate.id == currentID,
                isSaved: isSaved,
                recentLatencyMs: latency
            )
        }
    }

    /// "自动" for source only: remove the saved source and keep any saved quality.
    func clearSourcePreference(for track: Track) {
        preferences.clearSource(identityKey: track.identityKey)
    }

    /// "自动" for quality only: remove the saved quality and keep any saved source.
    func clearQualityPreference(for track: Track) {
        preferences.clearQuality(identityKey: track.identityKey)
    }

    /// "自动": remove both source and quality preferences for this song.
    func clearSavedPreference(for track: Track) {
        preferences.clear(identityKey: track.identityKey)
    }

    /// "自动" for the song that is playing now. The current audio is left alone;
    /// the next load (or `reloadCurrentTrackUsingAutomaticSettings()`) resolves
    /// automatically again.
    func clearSavedPreferenceForCurrentTrack() {
        guard let track = currentTrack else { return }
        clearSavedPreference(for: track)
    }

    /// Re-resolves the current song with automatic source routing and the global
    /// quality setting after the saved preference has been cleared.
    func reloadCurrentTrackUsingAutomaticSettings() {
        guard let track = currentTrack, track.kind == .remote else { return }
        clearSavedPreferenceForCurrentTrack()
        invalidatePrefetchCache()
        // Passing the global setting explicitly bypasses any stale saved quality.
        loadAndPlay(track, preferredQuality: settings.settings.preferredQuality)
    }

    /// "自动" source with immediate effect: forget the source choice and
    /// re-resolve the current song through normal automatic routing.
    func reloadCurrentTrackUsingAutomaticSource() {
        guard let track = currentTrack, track.kind == .remote else { return }
        clearSourcePreference(for: track)
        invalidatePrefetchCache()
        loadAndPlay(track)
    }

    /// "自动" quality with immediate effect: forget the quality choice and
    /// re-resolve at the global quality setting, keeping any saved source.
    func reloadCurrentTrackUsingAutomaticQuality() {
        guard let track = currentTrack, track.kind == .remote else { return }
        clearQualityPreference(for: track)
        invalidatePrefetchCache()
        loadAndPlay(track, preferredQuality: settings.settings.preferredQuality)
    }

    /// Re-resolves and reloads the current song after a failure. The current
    /// primary source is tried first and the saved source/quality choices are
    /// kept, so the same route is tried again without forgetting the user's
    /// preference.
    func retryCurrentTrack() {
        guard let track = currentTrack else { return }
        if let primary = track.primaryCandidate {
            loadAndPlay(track, forcingCandidate: primary)
        } else {
            loadAndPlay(track)
        }
    }

    /// Whether a candidate's source is currently enabled and able to resolve.
    /// The Now Playing source menu uses this to disable unavailable choices.
    func isSourceAvailable(_ candidate: TrackCandidate) -> Bool {
        guard let registry else { return true }
        if let payload = candidate.lx {
            return registry.lxSources?.qualities(for: payload.platform).isEmpty == false
        }
        if let payload = candidate.musicFree {
            return registry.musicFreeSources?.isAvailable(scriptID: payload.scriptID) ?? false
        }
        return registry.source(withID: candidate.sourceID) != nil
            && registry.isEnabled(candidate.sourceID)
    }

    /// Clears every per-song source/quality preference. Called by reset-all-data
    /// integrations; queue state is cleared separately by `stop()`.
    func clearAllPlaybackPreferences() {
        preferences.clearAll()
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
        loadingWatchdogTask?.cancel()
        loadingWatchdogTask = nil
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
        pendingResumePosition = nil
        triedSourceCandidateIDs = []
        automaticSourceFallbacks = 0
        isRestoredSession = false
        clearPersistedPlaybackState()
        updateNowPlayingInfo()
    }

    // MARK: - Session persistence

    /// Snapshot construction is cheap value copies on the main actor; JSON
    /// encoding and the atomic file write happen on `playbackStateWriter`'s
    /// serial utility queue so large queues never hitch the UI.
    private func persistPlaybackState() {
        guard let track = currentTrack,
              let index = currentIndex,
              queue.indices.contains(index) else {
            clearPersistedPlaybackState()
            return
        }
        let snapshot = PlaybackStateSnapshot(
            queue: queue,
            originalQueue: originalQueue.isEmpty ? queue : originalQueue,
            currentIndex: index,
            isShuffled: isShuffled,
            repeatMode: repeatMode,
            currentTime: max(0, clock.currentTime),
            duration: clock.duration > 0 ? clock.duration : track.duration,
            savedAt: Date()
        )
        playbackStateWriter.save(snapshot)
    }

    private func clearPersistedPlaybackState() {
        playbackStateWriter.clear()
    }

    /// Restores the last session as a paused, ready-to-resume state. Nothing is
    /// resolved, downloaded or played here; pressing play starts from
    /// `clock.currentTime`. Locally vanished files are dropped gracefully.
    private func restorePlaybackState() {
        guard let snapshot = DiskStore.load(PlaybackStateSnapshot.self, from: playbackStateFileName) else {
            return
        }
        let normalizedQueue = snapshot.queue.map { preferences.applyingSourcePreference(to: $0) }
        let playable = normalizedQueue.enumerated().filter { isRestorableTrack($0.element) }
        guard !playable.isEmpty else {
            clearPersistedPlaybackState()
            return
        }
        let restoredQueue = playable.map(\.element)

        var chosenIndex = 0
        if let savedIndex = snapshot.currentIndex, snapshot.queue.indices.contains(savedIndex) {
            if let exact = playable.firstIndex(where: { $0.offset == savedIndex }) {
                chosenIndex = exact
            } else if let next = playable.first(where: { $0.offset > savedIndex }) {
                chosenIndex = playable.firstIndex(where: { $0.offset == next.offset }) ?? 0
            } else if let previous = playable.last(where: { $0.offset < savedIndex }) {
                chosenIndex = playable.firstIndex(where: { $0.offset == previous.offset }) ?? 0
            }
        }
        let restoredCurrent = restoredQueue[chosenIndex]

        var restoredOriginal = snapshot.originalQueue
            .map { preferences.applyingSourcePreference(to: $0) }
            .filter { isRestorableTrack($0) }
        if !restoredOriginal.contains(where: { $0.identityKey == restoredCurrent.identityKey }) {
            restoredOriginal.insert(restoredCurrent, at: min(chosenIndex, restoredOriginal.count))
        }
        if restoredOriginal.isEmpty {
            restoredOriginal = restoredQueue
        }

        queue = restoredQueue
        originalQueue = restoredOriginal
        currentIndex = chosenIndex
        currentTrack = restoredCurrent
        isShuffled = snapshot.isShuffled
        repeatMode = snapshot.repeatMode
        isRestoredSession = true
        isPlaying = false
        isLoading = false
        isBuffering = false
        errorMessage = nil
        pendingResumePosition = nil

        let savedDuration = snapshot.duration ?? 0
        let restoredDuration = savedDuration > 0 ? savedDuration : (restoredCurrent.duration ?? 0)
        clock.duration = restoredDuration
        let savedTime = max(0, snapshot.currentTime)
        if restoredDuration > 0, savedTime >= restoredDuration - 0.5 {
            clock.currentTime = 0
        } else if restoredDuration > 0 {
            clock.currentTime = min(savedTime, restoredDuration)
        } else {
            clock.currentTime = savedTime
        }
        loadArtwork(for: restoredCurrent)
        updateNowPlayingInfo()
    }

    /// Local and downloaded tracks are validated synchronously so a deleted
    /// file never resurrects a broken session. Remote tracks are validated when
    /// they are actually resolved, which keeps launch offline-friendly.
    private func isRestorableTrack(_ track: Track) -> Bool {
        switch track.kind {
        case .demo:
            return DemoLibrary.shared.audioURL(for: track) != nil
        case .local:
            guard let resource = track.resource else { return false }
            let url = DiskStore.localMusicDirectory.appendingPathComponent(resource)
            return FileManager.default.fileExists(atPath: url.path)
        case .downloaded:
            guard let resource = track.resource else { return false }
            let url = DiskStore.downloadsDirectory.appendingPathComponent(resource)
            return FileManager.default.fileExists(atPath: url.path)
        case .remote:
            return !track.allCandidates.isEmpty
        }
    }

    // MARK: - Loading

    /// Position to continue from when a restored or failed session has no
    /// player item yet. Scoped to the same song so selecting another queue item
    /// always starts at zero.
    private func resumePositionIfNeeded(for track: Track) -> TimeInterval {
        guard player.currentItem == nil,
              let current = currentTrack,
              current.identityKey == track.identityKey,
              !isPlaying,
              clock.currentTime > 0 else { return 0 }
        let upper = clock.duration > 0 ? clock.duration : (track.duration ?? 0)
        guard upper <= 0 || clock.currentTime < upper - 0.5 else { return 0 }
        return upper > 0 ? min(max(0, clock.currentTime), upper) : max(0, clock.currentTime)
    }

    /// Applies the seek deferred while a restored item becomes ready, then
    /// starts (or leaves paused) playback according to `isPlaying`.
    private func applyPendingResumeIfNeeded() {
        guard let resume = pendingResumePosition else { return }
        pendingResumePosition = nil
        let upper = clock.duration > 0 ? clock.duration : (currentTrack?.duration ?? 0)
        let target: TimeInterval
        if upper > 0, resume >= upper - 0.5 {
            target = 0
        } else {
            target = upper > 0 ? min(max(0, resume), upper) : max(0, resume)
        }
        player.seek(
            to: CMTime(seconds: target, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
        clock.currentTime = target
        if isPlaying {
            player.play()
        }
        updateNowPlayingInfo()
    }

    private func startQueueItem(at index: Int) {
        guard queue.indices.contains(index) else { return }
        currentIndex = index
        loadAndPlay(queue[index])
    }

    private func loadAndPlay(
        _ track: Track,
        allowingAudioProcessing: Bool = true,
        preferredQuality: AudioQuality? = nil,
        resumeAtOverride: TimeInterval? = nil,
        forcingCandidate: TrackCandidate? = nil,
        preservingSourceState: Bool = false
    ) {
        // A fresh load starts a new source-fallback history. Automatic fallbacks
        // and the audio-mix retry keep the current history instead.
        if !preservingSourceState {
            triedSourceCandidateIDs = []
            automaticSourceFallbacks = 0
        }
        // A saved source choice is promoted before resolving/prefetching. The
        // queue entry is updated too so badges and persistence stay consistent.
        // Automatic source fallbacks force the next candidate without clearing
        // (or being overridden by) the user's saved choice.
        let targetTrack: Track
        if let forcingCandidate {
            targetTrack = promotedTrack(track, candidate: forcingCandidate)
        } else if preservingSourceState {
            targetTrack = track
        } else {
            targetTrack = preferences.applyingSourcePreference(to: track)
        }
        if targetTrack.id != track.id {
            replaceQueueTrack(with: targetTrack)
        }
        // Restored sessions have no AVPlayerItem yet; remember the displayed
        // position so pressing play resumes there instead of at zero.
        let resumePosition = resumeAtOverride ?? resumePositionIfNeeded(for: targetTrack)

        cancelCrossfade(restoreVolume: true)
        if activeFadePurpose == .sleepTimerMinutes || activeFadePurpose == .sleepTimerEndOfTrack {
            cancelSleepTimer()
        }
        loadTask?.cancel()
        loadingWatchdogTask?.cancel()
        loadingWatchdogTask = nil
        let token = UUID()
        loadToken = token
        currentLoadAllowsAudioProcessing = allowingAudioProcessing
        failedPreloadIndex = nil
        var cachedTrack: PrefetchedTrack?
        if preferredQuality == nil, allowingAudioProcessing {
            if let cached = prefetchedTracks[targetTrack.id],
               cached.item.status != .failed {
                cachedTrack = cached
            } else if let cached = previousCachedTrack,
                      cached.track.id == targetTrack.id,
                      cached.item.status != .failed {
                // The immediate previous track was resolved and prepared while
                // the current one played. Consume it once, then rebuild the
                // previous lookahead for the new queue position.
                cachedTrack = cached
                clearPreviousPrefetch()
            }
        }
        prefetchedTracks.removeValue(forKey: targetTrack.id)

        isLoading = true
        isPlaying = false
        isRestoredSession = false
        isBuffering = false
        errorMessage = nil
        pendingResumePosition = nil
        clock.currentTime = resumePosition
        clock.duration = targetTrack.duration ?? 0
        activeSourceName = nil
        activeQuality = nil
        artworkImage = nil
        currentTrack = targetTrack

        player.pause()
        player.volume = 1
        itemCancellables.removeAll()
        player.replaceCurrentItem(with: nil)
        currentDSPContext = nil
        updateNowPlayingInfo()
        persistPlaybackState()

        loadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let interval = self.performanceSignposter.beginInterval("Track load")
            defer { self.performanceSignposter.endInterval("Track load", interval) }
            do {
                let resolved: ResolvedPlayback
                let prepared: (item: AVPlayerItem, context: AudioDSPContext?)
                if let cachedTrack {
                    resolved = cachedTrack.resolved
                    prepared = (cachedTrack.item, cachedTrack.dspContext)
                } else {
                    resolved = try await self.resolvePlaybackWithPreferences(
                        track: targetTrack,
                        preferredQuality: preferredQuality,
                        forcingCandidate: forcingCandidate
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
                // The resolver caches every candidate it considered (including
                // synthesized JSON/MusicFree routes for chart tracks). Merge
                // them into the displayed track so the source menu can offer
                // them, then pass the enriched track to the player.
                let playableTrack = self.mergeCachedCandidates(into: targetTrack)
                self.beginPlayback(
                    track: playableTrack,
                    resolved: resolved,
                    item: prepared.item,
                    dspContext: prepared.context,
                    resumeAt: resumePosition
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
                // Keep the cached candidates available in the failure menu even
                // when this load never resolved successfully.
                self.mergeCachedCandidates(into: targetTrack)
                self.errorMessage = error.localizedDescription
                self.updateNowPlayingInfo()
                self.persistPlaybackState()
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
            let context = AudioDSPContext(settings: currentSettings)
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
        dspContext: AudioDSPContext?,
        resumeAt: TimeInterval = 0
    ) {
        observe(item: item)
        currentDSPContext = dspContext
        if let dspContext {
            let currentSettings = settings.settings
            dspContext.update(settings: currentSettings)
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
        if resumeAt > 0 {
            // Wait for the item to become ready, then seek before starting so
            // restored playback does not briefly play from the beginning.
            pendingResumePosition = resumeAt
            clock.currentTime = resumeAt
            if item.status == .readyToPlay {
                applyPendingResumeIfNeeded()
            }
        } else {
            pendingResumePosition = nil
            player.play()
        }
        if item.status == .readyToPlay {
            // The status publisher may have fired before the item became the
            // current item (the guard in handleItemStatus ignores it). Replay
            // it after setup so isLoading never stays true for an already-ready
            // item and the resume position is applied correctly.
            handleItemStatus(.readyToPlay, item: item)
        }
        library.recordPlayed(track)
        loadArtwork(for: track)
        updateNowPlayingInfo()
        persistPlaybackState()
        prefetchUpcomingTracks()

        // A validated URL can still leave AVPlayer stuck in `.unknown`
        // (slow CDN, expired token). Without this the UI stays on
        // "正在解析播放地址…" forever and retry is disabled. Give the item
        // 20 seconds, then surface the failure so auto source fallback can run.
        loadingWatchdogTask?.cancel()
        loadingWatchdogTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard !Task.isCancelled, let self else { return }
            guard self.isLoading,
                  self.player.currentItem === item,
                  item.status != .readyToPlay else { return }
            self.handlePlaybackFailure(
                String(localized: "音频加载超时，请重试。")
            )
        }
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
            loadingWatchdogTask?.cancel()
            loadingWatchdogTask = nil
            applyPendingResumeIfNeeded()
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
            handlePlaybackFailure(
                item.error?.localizedDescription ?? String(localized: "音频加载失败，请重试。")
            )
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
            message = String(localized: "播放中断，请重试。")
        }
        handlePlaybackFailure(message)
    }

    private func handlePlaybackFailure(_ message: String) {
        loadingWatchdogTask?.cancel()
        loadingWatchdogTask = nil
        cancelCrossfade(restoreVolume: true)
        if sleepTimerMode == .endOfTrack {
            cancelSleepTimer()
        }
        isLoading = false
        isPlaying = false
        isBuffering = false
        currentDSPContext = nil
        player.volume = 1
        player.replaceCurrentItem(with: nil)

        // A source can resolve a valid URL and still fail inside AVPlayer
        // (expired stream, unsupported codec, ...). Try the next candidate
        // before surfacing an error; only the final failure is shown.
        markFailedSourceCandidate()
        if attemptAutomaticSourceFallback() {
            return
        }
        errorMessage = message
        updateNowPlayingInfo()
    }

    /// Records the candidate that AVPlayer just rejected so automatic fallback
    /// never retries the same source. `ResolvedPlayback` only carries the
    /// source display name, so every candidate sharing that name is treated as
    /// attempted; the primary candidate is the fallback when nothing matches.
    private func markFailedSourceCandidate() {
        guard let track = currentTrack else { return }
        if let name = activeSourceName, !name.isEmpty {
            let matching = track.allCandidates.filter {
                displayName(for: $0, track: track) == name
            }
            if !matching.isEmpty {
                triedSourceCandidateIDs.formUnion(matching.map(\.id))
                return
            }
        }
        if let primary = track.primaryCandidate {
            triedSourceCandidateIDs.insert(primary.id)
        }
    }

    /// Moves to the next untried, currently available candidate after an
    /// AVPlayer-level failure. The user's saved source preference is left
    /// untouched, and the retry count is capped to avoid an endless loop.
    @discardableResult
    private func attemptAutomaticSourceFallback() -> Bool {
        guard let track = currentTrack, track.kind == .remote else { return false }
        guard automaticSourceFallbacks < maximumAutomaticSourceFallbacks else { return false }
        // Pick up any candidate the registry cached after the last enrichment
        // (for example a newly enabled source) before choosing the next route.
        let enrichedTrack = mergeCachedCandidates(into: track)
        let candidates = orderedPlaybackCandidates(for: enrichedTrack)
        guard let next = candidates.first(where: {
            !triedSourceCandidateIDs.contains($0.id) && isSourceAvailable($0)
        }) else { return false }
        automaticSourceFallbacks += 1
        loadAndPlay(
            enrichedTrack,
            forcingCandidate: next,
            preservingSourceState: true
        )
        return true
    }

    /// Cached playback candidates (including synthesized JSON/MusicFree routes)
    /// followed by any candidate the track already carries, in registry order.
    /// Cache-only: never performs network work.
    private func orderedPlaybackCandidates(for track: Track) -> [TrackCandidate] {
        var ordered: [TrackCandidate] = []
        var seen: Set<String> = []
        if let cached = registry?.cachedPlaybackCandidates(for: track) {
            for candidate in cached where seen.insert(candidate.id).inserted {
                ordered.append(candidate)
            }
        }
        for candidate in track.allCandidates where seen.insert(candidate.id).inserted {
            ordered.append(candidate)
        }
        return ordered
    }

    /// One-shot safety net for sources where attaching an audio tap makes the
    /// item fail: reload the same track with plain, unprocessed playback.
    private func retryLoadWithoutAudioProcessing(_ track: Track) {
        cancelCrossfade(restoreVolume: true)
        // Keep the position if the item was already resuming/playing; the
        // audio-tap fallback should never cost the user their place.
        let resumeAt = pendingResumePosition
            ?? (clock.currentTime > 0 ? clock.currentTime : nil)
        loadAndPlay(
            track,
            allowingAudioProcessing: false,
            resumeAtOverride: resumeAt,
            // Keep the current primary source and the tried-candidate history;
            // this is a plain-playback retry, not a fresh source selection.
            preservingSourceState: true
        )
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
            persistPlaybackState()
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
            persistPlaybackState()
        }
    }

    private func handleTimeUpdate(_ seconds: TimeInterval) {
        // During a restored/loading gap there is no item; stale time callbacks
        // must not overwrite the saved position shown in the mini player.
        guard currentTrack != nil, player.currentItem != nil else { return }
        if duration <= 0 {
            let loaded = player.currentItem?.duration.seconds ?? .nan
            if loaded.isFinite, loaded > 0 {
                if clock.duration != loaded {
                    clock.duration = loaded
                }
            }
        }
        guard seconds.isFinite else { return }
        let upper = duration > 0 ? duration : max(0, seconds)
        let clampedTime = min(max(0, seconds), upper)
        // Skip no-op writes: `@Published` invalidates observers even when the
        // value is unchanged.
        if clock.currentTime != clampedTime {
            clock.currentTime = clampedTime
        }

        if crossfadeEnabled {
            prepareNextTrackForCrossfadeIfNeeded()
            maybeStartOverlapCrossfade()
        }
        maybeStartEndOfTrackSleepFade()

        let now = Date()
        if now.timeIntervalSince(lastNowPlayingUpdate) >= nowPlayingUpdateInterval {
            updateNowPlayingInfo()
        }
        if now.timeIntervalSince(lastPlaybackStateSave) >= playbackStateSaveInterval {
            lastPlaybackStateSave = now
            persistPlaybackState()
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
            if let image = ImageCache.shared.cachedLocalImage(for: localURL) {
                artworkImage = image
                updateNowPlayingInfo()
                return
            }
            if FileManager.default.fileExists(atPath: localURL.path) {
                let token = loadToken
                Task { @MainActor [weak self] in
                    let image = await ImageCache.shared.localImage(for: localURL)
                    guard let self, self.loadToken == token,
                          self.currentTrack?.identityKey == track.identityKey else { return }
                    if let image {
                        self.artworkImage = image
                        self.updateNowPlayingInfo()
                        return
                    }
                    // A corrupt/unreadable local cover should not hide a valid
                    // remote cover for the same track.
                    guard let remoteURL = track.coverImageURL else { return }
                    if let remoteImage = await ImageCache.shared.image(for: remoteURL),
                       self.loadToken == token,
                       self.currentTrack?.identityKey == track.identityKey {
                        self.artworkImage = remoteImage
                        self.updateNowPlayingInfo()
                    }
                }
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
            nowPlayingArtwork = nil
            nowPlayingArtworkImage = nil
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
            if nowPlayingArtwork == nil || nowPlayingArtworkImage !== artworkImage {
                nowPlayingArtwork = MPMediaItemArtwork(boundsSize: artworkImage.size) { _ in
                    artworkImage
                }
                nowPlayingArtworkImage = artworkImage
            }
            if let nowPlayingArtwork {
                info[MPMediaItemPropertyArtwork] = nowPlayingArtwork
            }
        } else {
            nowPlayingArtwork = nil
            nowPlayingArtworkImage = nil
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
        let requested = crossfadeSeconds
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
        guard crossfadeEnabled else { return false }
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
        if !prefetchStates.isEmpty { prefetchStates = [:] }
        clearPreviousPrefetch()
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
        prefetchStates = Dictionary(uniqueKeysWithValues: ids.map { id in
            (id, prefetchedTracks[id] != nil ? .ready : .preparing)
        })
        prefetchTask?.cancel()
        prefetchTask = nil
        prefetchToken = UUID()

        let missing = upcoming.filter { prefetchedTracks[$0.id] == nil }
        guard !missing.isEmpty else {
            updatePreviousPrefetchIfNeeded()
            return
        }

        let token = prefetchToken
        prefetchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let interval = self.performanceSignposter.beginInterval("Prefetch next tracks")
            defer {
                self.performanceSignposter.endInterval("Prefetch next tracks", interval)
            }
            for track in missing {
                if Task.isCancelled || self.prefetchToken != token { break }
                do {
                    let resolved = try await self.resolvePlaybackWithPreferences(
                        track: track,
                        preferredQuality: nil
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
                        context.update(settings: current)
                    }
                    self.prefetchedTracks[track.id] = PrefetchedTrack(
                        track: track,
                        resolved: resolved,
                        item: prepared.item,
                        dspContext: prepared.context
                    )
                    self.prefetchStates[track.id] = .ready
                } catch is CancellationError {
                    break
                } catch {
                    // A failed lookahead item is resolved normally when it is
                    // actually selected.
                    if self.prefetchToken == token {
                        self.prefetchStates[track.id] = .failed
                    }
                    continue
                }
            }
            if self.prefetchToken == token {
                self.prefetchTask = nil
            }
        }
        updatePreviousPrefetchIfNeeded()
    }

    // MARK: - Previous lookahead and source policy helpers

    private func previousPrefetchTargetIndex() -> Int? {
        guard let index = currentIndex, queue.indices.contains(index) else { return nil }
        if index > 0 { return index - 1 }
        if repeatMode == .all, queue.count > 1 { return queue.count - 1 }
        return nil
    }

    private func clearPreviousPrefetch() {
        previousPrefetchTask?.cancel()
        previousPrefetchTask = nil
        previousPrefetchToken = UUID()
        previousCachedTrack = nil
        previousPrefetchTargetID = nil
        if previousPrefetchState != nil { previousPrefetchState = nil }
        if previousPrefetchTrackID != nil { previousPrefetchTrackID = nil }
    }

    /// Keeps the immediate previous queue item resolved and prepared so manual
    /// (or repeat-all wrapped) previous transitions skip network resolution.
    /// Uses the same resolver quality policy as upcoming prefetch.
    private func updatePreviousPrefetchIfNeeded() {
        guard let index = currentIndex,
              queue.indices.contains(index),
              let targetIndex = previousPrefetchTargetIndex() else {
            clearPreviousPrefetch()
            return
        }
        let track = queue[targetIndex]
        guard track.id != queue[index].id else {
            clearPreviousPrefetch()
            return
        }
        // Already built, in flight, or failed for this target. Queue/source/
        // quality changes invalidate the cache, which allows a retry.
        if previousPrefetchTargetID == track.id { return }

        previousPrefetchTask?.cancel()
        previousPrefetchTask = nil
        previousPrefetchToken = UUID()
        previousCachedTrack = nil
        previousPrefetchTargetID = track.id
        if previousPrefetchTrackID != track.id { previousPrefetchTrackID = track.id }
        if previousPrefetchState != PlaybackCacheState.preparing {
            previousPrefetchState = .preparing
        }

        let token = previousPrefetchToken
        previousPrefetchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let interval = self.performanceSignposter.beginInterval("Prefetch previous track")
            defer {
                self.performanceSignposter.endInterval("Prefetch previous track", interval)
            }
            do {
                let resolved = try await self.resolvePlaybackWithPreferences(
                    track: track,
                    preferredQuality: nil
                )
                try Task.checkCancellation()
                guard self.previousPrefetchToken == token else { return }
                let prepared = await self.makePlayerItem(
                    for: resolved,
                    allowingAudioProcessing: true
                )
                try Task.checkCancellation()
                guard self.previousPrefetchToken == token,
                      let currentIndex = self.currentIndex,
                      let expected = self.previousPrefetchTargetIndex(),
                      self.queue.indices.contains(expected),
                      self.queue[expected].id == track.id,
                      expected != currentIndex else { return }
                if let context = prepared.context {
                    context.update(settings: self.settings.settings)
                }
                self.previousCachedTrack = PrefetchedTrack(
                    track: track,
                    resolved: resolved,
                    item: prepared.item,
                    dspContext: prepared.context
                )
                self.previousPrefetchState = .ready
                self.previousPrefetchTask = nil
            } catch is CancellationError {
                // A newer target superseded this lookahead.
            } catch {
                guard self.previousPrefetchToken == token else { return }
                self.previousPrefetchTask = nil
                self.previousPrefetchState = .failed
            }
        }
    }

    /// Resolves with the per-song quality/source policy applied. A forced
    /// candidate (automatic source fallback) is tried first, otherwise a saved
    /// source is tried first as a constrained candidate; in both cases the
    /// normal multi-source fallback runs if that source is unavailable.
    private func resolvePlaybackWithPreferences(
        track: Track,
        preferredQuality: AudioQuality?,
        forcingCandidate: TrackCandidate? = nil
    ) async throws -> ResolvedPlayback {
        let identityKey = track.identityKey
        let quality = preferredQuality
            ?? preferences.quality(for: identityKey)
            ?? settings.settings.preferredQuality
        let startedAt = Date()
        let resolved: ResolvedPlayback

        if let forcingCandidate {
            var forced = Track.from(candidate: forcingCandidate)
            forced.alternates = []
            do {
                resolved = try await resolver.resolve(track: forced, preferredQuality: quality, allowSynthesis: false)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                // The forced source cannot resolve right now: fall back to the
                // normal multi-source routing so a transient failure is not
                // fatal.
                resolved = try await resolver.resolve(track: track, preferredQuality: quality)
            }
        } else if track.kind == .remote,
           let preference = preferences.preference(for: identityKey),
           let candidate = preferences.matchingCandidate(for: track, preference: preference) {
            var forced = Track.from(candidate: candidate)
            forced.alternates = []
            do {
                resolved = try await resolver.resolve(track: forced, preferredQuality: quality, allowSynthesis: false)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                // The saved source is gone or failed validation: keep the user's
                // quality choice but let automatic routing find another source.
                resolved = try await resolver.resolve(track: track, preferredQuality: quality)
            }
        } else {
            resolved = try await resolver.resolve(track: track, preferredQuality: quality)
        }
        try Task.checkCancellation()
        let latencyMs = max(1, Int(Date().timeIntervalSince(startedAt) * 1000))
        preferences.recordResolution(
            identityKey: identityKey,
            sourceName: resolved.sourceName,
            quality: resolved.quality,
            latencyMs: latencyMs
        )
        return resolved
    }

    private func displayName(for candidate: TrackCandidate, track: Track) -> String {
        if let registry {
            return registry.displayName(for: candidate.sourceID)
        }
        if let preference = preferences.preference(for: track.identityKey),
           preference.sourceID == candidate.sourceID,
           let name = preference.sourceName,
           !name.isEmpty {
            return name
        }
        if let platform = candidate.lx?.platform {
            return platform.title
        }
        if let payload = candidate.musicFree {
            if let name = registry?.musicFreeSources?.displayName(for: payload.scriptID), !name.isEmpty {
                return name
            }
            return String(localized: "MusicFree 音源")
        }
        return candidate.sourceID
    }

    private func replaceQueueTrack(with track: Track) {
        if let index = queue.firstIndex(where: { $0.identityKey == track.identityKey }) {
            queue[index] = track
        }
        if let index = originalQueue.firstIndex(where: { $0.identityKey == track.identityKey }) {
            originalQueue[index] = track
        }
    }

    /// Merges the registry's cached playback candidates (synthesized JSON or
    /// MusicFree routes plus whatever the last resolution observed) into the
    /// track's alternates. Cache-only: this never performs network work. The
    /// primary candidate is never replaced and duplicates are skipped by id.
    /// The current track and its queue entries are updated so the source menu
    /// and persistence observe the enriched list.
    @discardableResult
    private func mergeCachedCandidates(into track: Track) -> Track {
        guard track.kind == .remote, let registry else { return track }
        let cached = registry.cachedPlaybackCandidates(for: track)
        guard !cached.isEmpty else { return track }
        var updated = track
        // `Track.merge` only fills in primary metadata and appends unseen
        // alternates, so the primary source identity is never replaced.
        for candidate in cached {
            updated.merge(candidate: candidate)
        }
        guard updated != track else { return track }
        if currentTrack?.identityKey == updated.identityKey {
            currentTrack = updated
        }
        replaceQueueTrack(with: updated)
        return updated
    }

    /// Returns `track` with `candidate` promoted to its primary source while
    /// keeping the song identity (title/artist/album) and every candidate as an
    /// alternate. Automatic source fallback uses this so the queue entry, the
    /// current-track identity and the saved per-song policy stay aligned.
    private func promotedTrack(_ track: Track, candidate: TrackCandidate) -> Track {
        var updated = track
        updated.id = "remote::\(candidate.sourceID)::\(candidate.remoteID)"
        updated.sourceID = candidate.sourceID
        updated.remoteID = candidate.remoteID
        updated.qualities = Array(Set(track.qualities).union(candidate.qualities)).sorted(by: >)
        updated.lx = candidate.lx
        updated.musicFree = candidate.musicFree
        updated.alternates = track.allCandidates.filter { $0.id != candidate.id }
        if updated.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !candidate.album.isEmpty {
            updated.album = candidate.album
        }
        if (updated.coverURL ?? "").isEmpty,
           let cover = candidate.coverURL,
           !cover.isEmpty {
            updated.coverURL = cover
        }
        if updated.duration == nil {
            updated.duration = candidate.duration
        }
        return updated
    }

    /// Resolves and loads the next queue item into `standbyPlayer`, so the
    /// overlapping crossfade can begin without waiting for network/asset setup.
    private func prepareNextTrackForCrossfadeIfNeeded() {
        guard crossfadeEnabled else { return }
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
            let interval = self.performanceSignposter.beginInterval("Crossfade preload")
            defer {
                self.performanceSignposter.endInterval("Crossfade preload", interval)
            }
            do {
                let resolved = try await self.resolvePlaybackWithPreferences(
                    track: nextTrack,
                    preferredQuality: nil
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
                    context.update(settings: currentSettings)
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
        guard crossfadeEnabled else { return }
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
        // A crossfade advances to a different song, so its source-fallback
        // history starts fresh.
        triedSourceCandidateIDs = []
        automaticSourceFallbacks = 0
        // The crossfade preload resolved through the same registry cache, so
        // enrich the now-current track before the source menu renders it.
        let playableTrack = mergeCachedCandidates(into: incoming.track)
        isRestoredSession = false
        activeSourceName = incoming.resolved.sourceName
        activeQuality = incoming.resolved.quality
        currentDSPContext = incoming.dspContext
        if let context = currentDSPContext {
            let currentSettings = settings.settings
            context.update(settings: currentSettings)
        }
        currentLoadAllowsAudioProcessing = true
        isLoading = false
        isPlaying = true
        errorMessage = nil

        let loadedDuration = incoming.item.duration.seconds
        if loadedDuration.isFinite, loadedDuration > 0 {
            clock.duration = loadedDuration
        } else {
            clock.duration = playableTrack.duration ?? 0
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
        library.recordPlayed(playableTrack)
        loadArtwork(for: playableTrack)
        updateNowPlayingInfo()
        persistPlaybackState()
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
        settings.settings.applyCurrentAudioRouteProfile()
        guard let info = notification.userInfo,
              let rawReason = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason),
              reason == .oldDeviceUnavailable else { return }
        pause()
    }
}
