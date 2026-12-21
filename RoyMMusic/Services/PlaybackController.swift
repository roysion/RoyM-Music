import Foundation
import AVFoundation
import Combine
import MediaPlayer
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

@MainActor
final class PlaybackController: ObservableObject {
    @Published private(set) var currentTrack: Track?
    @Published private(set) var queue: [Track] = []
    @Published private(set) var currentIndex: Int?
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    @Published private(set) var isBuffering = false
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var isShuffled = false
    @Published private(set) var activeSourceName: String?
    @Published private(set) var activeQuality: AudioQuality?
    @Published var repeatMode: RepeatMode = .off
    @Published var errorMessage: String?

    private let player = AVPlayer()
    private let resolver: MediaResolver
    private let library: LibraryStore
    private let settings: SettingsStore
    private var originalQueue: [Track] = []
    private var loadTask: Task<Void, Never>?
    private var loadToken = UUID()
    private var timeObserver: Any?
    private var itemCancellables: Set<AnyCancellable> = []
    private var playerCancellables: Set<AnyCancellable> = []
    private var artworkImage: UIImage?
    private var lastNowPlayingUpdate = Date.distantPast
    private var wasPlayingBeforeInterruption = false

    init(resolver: MediaResolver, library: LibraryStore, settings: SettingsStore) {
        self.resolver = resolver
        self.library = library
        self.settings = settings
        configureAudioSession()
        configureRemoteCommands()
        observePlayer()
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
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor [weak self] in
                self?.handleTimeUpdate(time.seconds)
            }
        }

        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                Task { @MainActor [weak self] in
                    self?.isBuffering = status == .waitingToPlayAtSpecifiedRate
                }
            }
            .store(in: &playerCancellables)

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
            startQueueItem(at: index + 1)
        } else if repeatMode == .all {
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
            startQueueItem(at: index - 1)
        } else if repeatMode == .all {
            startQueueItem(at: queue.count - 1)
        } else {
            seek(to: 0)
        }
    }

    func seek(to time: TimeInterval) {
        guard currentTrack != nil else { return }
        let upper = duration > 0 ? duration : max(0, time)
        let clamped = min(max(time, 0), upper)
        player.seek(
            to: CMTime(seconds: clamped, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
        currentTime = clamped
        updateNowPlayingInfo()
    }

    func jump(toQueueIndex index: Int) {
        guard queue.indices.contains(index) else { return }
        startQueueItem(at: index)
    }

    /// Adds a song to the queue only if it isn't already queued.
    func playNext(_ track: Track) {
        guard !queue.contains(where: { $0.identityKey == track.identityKey }) else { return }
        if queue.isEmpty || currentTrack == nil {
            play(track, in: [track])
            return
        }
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
    }

    func enqueue(_ track: Track) {
        guard !queue.contains(where: { $0.identityKey == track.identityKey }) else { return }
        if currentTrack == nil || queue.isEmpty {
            play(track, in: [track])
            return
        }
        queue.append(track)
        if !originalQueue.contains(where: { $0.identityKey == track.identityKey }) {
            originalQueue.append(track)
        }
    }

    func removeFromQueue(at index: Int) {
        guard queue.indices.contains(index), index != currentIndex else { return }
        let removed = queue.remove(at: index)
        if let current = currentIndex, index < current {
            currentIndex = current - 1
        }
        originalQueue.removeAll { $0.identityKey == removed.identityKey }
    }

    func clearUpcoming() {
        guard let current = currentIndex else { return }
        queue = Array(queue.prefix(current + 1))
        let kept = Set(queue.map { $0.identityKey })
        originalQueue.removeAll { !kept.contains($0.identityKey) }
    }

    func toggleShuffle() {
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
    }

    func cycleRepeatMode() {
        repeatMode = repeatMode.next
    }

    func stop() {
        loadTask?.cancel()
        loadTask = nil
        loadToken = UUID()
        itemCancellables.removeAll()
        player.pause()
        player.replaceCurrentItem(with: nil)
        currentTrack = nil
        queue = []
        originalQueue = []
        currentIndex = nil
        isPlaying = false
        isLoading = false
        isBuffering = false
        currentTime = 0
        duration = 0
        activeSourceName = nil
        activeQuality = nil
        artworkImage = nil
        errorMessage = nil
        updateNowPlayingInfo()
    }

    // MARK: - Loading

    private func startQueueItem(at index: Int) {
        guard queue.indices.contains(index) else { return }
        currentIndex = index
        loadAndPlay(queue[index])
    }

    private func loadAndPlay(_ track: Track) {
        loadTask?.cancel()
        let token = UUID()
        loadToken = token

        isLoading = true
        isPlaying = false
        isBuffering = false
        errorMessage = nil
        currentTime = 0
        duration = track.duration ?? 0
        activeSourceName = nil
        activeQuality = nil
        artworkImage = nil
        currentTrack = track

        player.pause()
        itemCancellables.removeAll()
        player.replaceCurrentItem(with: nil)
        updateNowPlayingInfo()

        loadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let resolved = try await self.resolver.resolve(
                    track: track,
                    preferredQuality: self.settings.settings.preferredQuality
                )
                try Task.checkCancellation()
                guard self.loadToken == token else { return }
                self.beginPlayback(track: track, resolved: resolved)
            } catch is CancellationError {
                // A newer load superseded this one.
            } catch {
                guard self.loadToken == token else { return }
                self.isLoading = false
                self.isPlaying = false
                self.errorMessage = error.localizedDescription
                self.updateNowPlayingInfo()
            }
        }
    }

    private func beginPlayback(track: Track, resolved: ResolvedPlayback) {
        var options: [String: Any] = [
            AVURLAssetPreferPreciseDurationAndTimingKey: true
        ]
        if !resolved.headers.isEmpty {
            options["AVURLAssetHTTPHeaderFieldsKey"] = resolved.headers
        }
        let asset = AVURLAsset(url: resolved.url, options: options)
        let item = AVPlayerItem(asset: asset)
        observe(item: item)
        player.replaceCurrentItem(with: item)

        activeSourceName = resolved.sourceName
        activeQuality = resolved.quality
        isLoading = true
        isPlaying = true
        if let duration = track.duration, duration > 0 {
            self.duration = duration
        }
        activateAudioSession()
        player.play()
        library.recordPlayed(track)
        loadArtwork(for: track)
        updateNowPlayingInfo()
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
                    self?.handleTrackEnded()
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
        switch status {
        case .readyToPlay:
            let loadedDuration = item.duration.seconds
            if loadedDuration.isFinite, loadedDuration > 0 {
                duration = loadedDuration
            }
            isLoading = false
            updateNowPlayingInfo()
        case .failed:
            isLoading = false
            isPlaying = false
            isBuffering = false
            errorMessage = item.error?.localizedDescription ?? "音频加载失败，请重试。"
            player.replaceCurrentItem(with: nil)
            updateNowPlayingInfo()
        case .unknown:
            break
        @unknown default:
            break
        }
    }

    private func handleItemFailure(_ notification: Notification) {
        isLoading = false
        isPlaying = false
        isBuffering = false
        if let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error {
            errorMessage = error.localizedDescription
        } else {
            errorMessage = "播放中断，请重试。"
        }
        player.replaceCurrentItem(with: nil)
        updateNowPlayingInfo()
    }

    private func handleTrackEnded() {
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
            currentTime = duration
            updateNowPlayingInfo()
        }
    }

    private func handleTimeUpdate(_ seconds: TimeInterval) {
        guard currentTrack != nil else { return }
        if duration <= 0 {
            let loaded = player.currentItem?.duration.seconds ?? .nan
            if loaded.isFinite, loaded > 0 {
                duration = loaded
            }
        }
        guard seconds.isFinite else { return }
        let upper = duration > 0 ? duration : max(0, seconds)
        currentTime = min(max(0, seconds), upper)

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

    private func handleInterruption(_ notification: Notification) {
        guard let info = notification.userInfo,
              let rawType = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }

        switch type {
        case .began:
            wasPlayingBeforeInterruption = isPlaying
            if isPlaying {
                player.pause()
                isPlaying = false
                updateNowPlayingInfo()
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
