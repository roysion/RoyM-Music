import Foundation
import ActivityKit
import UIKit

/// Where the cover for the currently playing track can be found.
///
/// `LiveLyricsActivityManager` resolves the image off the main actor and sends
/// a tiny JPEG thumbnail through `ContentState.artworkData`. The widget
/// extension can then show it without needing access to the app's assets,
/// downloads directory, or network.
struct LiveLyricsArtworkSource: Hashable, Sendable {
    let assetName: String?
    let localCoverFile: String?
    let remoteURL: URL?

    init?(track: Track) {
        let asset = track.coverAssetName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let local = track.localCoverFile?.trimmingCharacters(in: .whitespacesAndNewlines)
        let assetName = (asset?.isEmpty ?? true) ? nil : asset
        let localCoverFile = (local?.isEmpty ?? true) ? nil : local
        let remoteURL = track.coverImageURL
        guard assetName != nil || localCoverFile != nil || remoteURL != nil else {
            return nil
        }
        self.assetName = assetName
        self.localCoverFile = localCoverFile
        self.remoteURL = remoteURL
    }

    /// Stable identity for the artwork lookup; a different track that uses the
    /// same cover reuses the cached thumbnail.
    var cacheKey: String {
        "\(assetName ?? "")|\(localCoverFile ?? "")|\(remoteURL?.absoluteString ?? "")"
    }
}

/// Loads and caches compact artwork thumbnails for the Live Activity.
///
/// ActivityKit rejects `ContentState` values whose encoded size exceeds 4 KB
/// (and `Data` is base64-encoded inside that JSON), so the artwork is always
/// downscaled and JPEG-compressed before it is handed to the manager. All
/// work happens off the main actor.
private actor LiveLyricsArtworkLoader {
    static let shared = LiveLyricsArtworkLoader()

    /// Keep the raw image well below the 4 KB state budget. The encoded JSON
    /// adds the rest of the lyric state, which the manager checks separately.
    private static let maxArtworkBytes = 1_536
    private static let maxCachedArtworks = 8

    private var cache: [String: Data] = [:]
    private var insertionOrder: [String] = []

    func artworkData(for source: LiveLyricsArtworkSource) async -> Data? {
        if let cached = cache[source.cacheKey] {
            return cached
        }

        guard let image = await loadImage(for: source),
              let data = Self.encodedThumbnail(from: image) else {
            return nil
        }

        cache[source.cacheKey] = data
        insertionOrder.append(source.cacheKey)
        while insertionOrder.count > Self.maxCachedArtworks {
            cache.removeValue(forKey: insertionOrder.removeFirst())
        }
        return data
    }

    private func loadImage(for source: LiveLyricsArtworkSource) async -> UIImage? {
        if let localCoverFile = source.localCoverFile {
            let url = DiskStore.downloadsDirectory.appendingPathComponent(localCoverFile)
            if let image = await ImageCache.shared.localImage(for: url) {
                return image
            }
        }
        if let assetName = source.assetName, let image = UIImage(named: assetName) {
            return image
        }
        if let remoteURL = source.remoteURL {
            return await ImageCache.shared.image(for: remoteURL)
        }
        return nil
    }

    /// Tries progressively smaller JPEGs until one fits the raw byte budget.
    /// The widget draws the artwork at roughly 26–30 pt, so these sizes cover
    /// 2×/3× screens while keeping payloads small.
    private static func encodedThumbnail(from image: UIImage) -> Data? {
        let attempts: [(side: CGFloat, quality: CGFloat)] = [
            (96, 0.55),
            (80, 0.50),
            (64, 0.45),
            (52, 0.40),
            (40, 0.35)
        ]
        for attempt in attempts {
            if let data = squareJPEG(from: image, side: attempt.side, quality: attempt.quality),
               data.count <= maxArtworkBytes {
                return data
            }
        }
        return nil
    }

    private static func squareJPEG(from image: UIImage, side: CGFloat, quality: CGFloat) -> Data? {
        let canvas = CGSize(width: side, height: side)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: canvas, format: format)
        let thumbnail = renderer.image { context in
            context.cgContext.setFillColor(CGColor(gray: 0, alpha: 1))
            context.cgContext.fill(CGRect(origin: .zero, size: canvas))

            let sourceSize = image.size
            guard sourceSize.width > 0, sourceSize.height > 0 else { return }
            let scale = max(side / sourceSize.width, side / sourceSize.height)
            let drawSize = CGSize(
                width: sourceSize.width * scale,
                height: sourceSize.height * scale
            )
            image.draw(in: CGRect(
                x: (side - drawSize.width) / 2,
                y: (side - drawSize.height) / 2,
                width: drawSize.width,
                height: drawSize.height
            ))
        }
        return thumbnail.jpegData(compressionQuality: quality)
    }
}

/// App-side manager for the Lock Screen / Dynamic Island lyrics Live Activity.
///
/// The app only needs to call `update(...)` when the playing track, the active
/// lyric line, or playback progress changes, and `stop()` when playback ends.
/// Calls are fire-and-forget, safe to repeat, and serialized internally: rapid
/// lyric-line changes coalesce into the latest state while only one
/// `Activity<LiveLyricsAttributes>` is ever requested.
///
/// Requirements that live outside this file:
/// - `NSSupportsLiveActivities` = `true` in `RoyMMusic/Resources/Info.plist`.
/// - The `RoyMMusicWidgets` WidgetKit extension (which declares the
///   `ActivityConfiguration`) embedded in the app.
///
/// Live Activities are only shown when the user has them enabled and the app
/// is allowed to start one (normally while the app is in the foreground). The
/// manager checks `ActivityAuthorizationInfo` on every pass and simply skips
/// updates when they are unavailable, so callers never need to care.
final class LiveLyricsActivityManager: @unchecked Sendable {
    static let shared = LiveLyricsActivityManager()

    /// ActivityKit's hard limit is 4 KB for the encoded content state. Leave a
    /// little headroom for differences in how ActivityKit encodes the state.
    private static let maxEncodedStateBytes = 3_900

    private let lock = NSLock()
    private var pendingState: LiveLyricsAttributes.ContentState?
    private var pendingStop = false
    private var isDraining = false
    private var latestState: LiveLyricsAttributes.ContentState?
    private var artworkSourceKey: String?
    private var artworkData: Data?
    private var artworkGeneration: UInt64 = 0

    private init() {}

    /// Whether the user currently allows Live Activities for this app.
    var isEnabled: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    /// `true` while this app has at least one lyric Live Activity on screen.
    var hasActiveActivity: Bool {
        !Activity<LiveLyricsAttributes>.activities.isEmpty
    }

    /// Starts the lyric Live Activity if needed, otherwise updates it.
    ///
    /// - Parameters:
    ///   - trackTitle: Title of the playing track.
    ///   - artist: Artist (or source) of the playing track.
    ///   - currentLine: The lyric line that is playing now. Pass an empty
    ///     string during instrumental gaps or when the track has no lyrics;
    ///     the widget shows a compact glyph or its localized empty state
    ///     instead of duplicating the title.
    ///   - nextLine: The following non-empty lyric line, or an empty string.
    ///   - progress: Optional normalized playback progress in `0...1`. Values
    ///     outside that range are clamped. Omit it to hide the progress bar.
    ///   - duration: Optional track duration in seconds. Together with
    ///     `progress` it lets the Lock Screen progress bar advance on its own
    ///     while playing; without it the bar is a static snapshot.
    ///   - isPlaying: Whether audio is currently playing.
    ///   - artwork: Cover source for the playing track. The manager loads a
    ///     small thumbnail off the main actor and publishes it in a follow-up
    ///     update; pass `nil` when the track has no cover or lyrics are being
    ///     disabled so the widget falls back to the RoyM mark.
    ///   - hasSyncedLyrics: Whether timed lyrics are available. `false` makes
    ///     the widget render its localized "no synced lyrics" state.
    ///   - translationLine: Translation of the active line, only when the
    ///     user's `showTranslation` setting is on. The widget uses it as the
    ///     secondary row instead of the next-line preview.
    ///
    /// The four-argument form
    /// `update(trackTitle:artist:currentLine:nextLine:)` is the minimal call
    /// site; the extra parameters have defaults.
    func update(
        trackTitle: String,
        artist: String,
        currentLine: String,
        nextLine: String,
        progress: Double? = nil,
        duration: Double? = nil,
        isPlaying: Bool = true,
        artwork: LiveLyricsArtworkSource? = nil,
        hasSyncedLyrics: Bool = false,
        translationLine: String? = nil
    ) {
        let sourceKey = artwork?.cacheKey
        var loadRequest: (source: LiveLyricsArtworkSource, generation: UInt64)?
        var shouldStartDrain = false

        lock.lock()
        if sourceKey != artworkSourceKey {
            artworkSourceKey = sourceKey
            artworkData = nil
            artworkGeneration &+= 1
            if let artwork {
                loadRequest = (artwork, artworkGeneration)
            }
        }

        var state = LiveLyricsAttributes.ContentState(
            trackTitle: trackTitle,
            artist: artist,
            currentLine: currentLine,
            nextLine: nextLine,
            progress: progress.map { min(max($0, 0), 1) },
            isPlaying: isPlaying,
            updatedAt: Date(),
            artworkData: artworkData,
            duration: duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil },
            hasSyncedLyrics: hasSyncedLyrics,
            translationLine: translationLine
        )
        state = Self.fittingArtwork(into: state)
        latestState = state
        pendingState = state
        pendingStop = false
        if !isDraining {
            isDraining = true
            shouldStartDrain = true
        }
        lock.unlock()

        if shouldStartDrain {
            Task.detached(priority: .userInitiated) { [weak self] in
                guard let self else { return }
                await self.drain()
            }
        }
        if let loadRequest {
            let source = loadRequest.source
            let generation = loadRequest.generation
            Task.detached(priority: .utility) { [weak self] in
                let data = await LiveLyricsArtworkLoader.shared.artworkData(for: source)
                guard !Task.isCancelled else { return }
                self?.applyArtwork(
                    data,
                    sourceKey: source.cacheKey,
                    generation: generation
                )
            }
        }
    }

    /// Ends every lyric Live Activity for this app immediately and cancels any
    /// update that has not been applied yet. Safe to call when nothing is
    /// showing.
    func stop() {
        lock.lock()
        pendingState = nil
        pendingStop = true
        latestState = nil
        artworkSourceKey = nil
        artworkData = nil
        artworkGeneration &+= 1
        let shouldStart = !isDraining
        if shouldStart { isDraining = true }
        lock.unlock()

        if shouldStart {
            Task.detached(priority: .utility) { [weak self] in
                guard let self else { return }
                await self.drain()
            }
        }
    }

    // MARK: - Serialized worker

    /// Applies a loaded thumbnail only if it belongs to the track that is still
    /// current, then pushes one follow-up update containing the artwork.
    private func applyArtwork(_ data: Data?, sourceKey: String, generation: UInt64) {
        lock.lock()
        guard generation == artworkGeneration, sourceKey == artworkSourceKey else {
            lock.unlock()
            return
        }
        let changed = artworkData != data
        artworkData = data
        guard changed, let current = latestState else {
            lock.unlock()
            return
        }

        var state = current
        state.artworkData = data
        state = Self.fittingArtwork(into: state)
        guard state != current else {
            lock.unlock()
            return
        }

        latestState = state
        pendingState = state
        pendingStop = false
        let shouldStart = !isDraining
        if shouldStart { isDraining = true }
        lock.unlock()

        if shouldStart {
            Task.detached(priority: .userInitiated) { [weak self] in
                guard let self else { return }
                await self.drain()
            }
        }
    }

    /// Keeps `ContentState` under ActivityKit's 4 KB limit. Artwork is the only
    /// optional field large enough to blow the budget, so it is dropped (and
    /// the widget falls back to the RoyM mark) when a long lyric line leaves
    /// insufficient room.
    private static func fittingArtwork(
        into state: LiveLyricsAttributes.ContentState
    ) -> LiveLyricsAttributes.ContentState {
        guard state.artworkData != nil else { return state }
        if let encoded = try? JSONEncoder().encode(state),
           encoded.count <= maxEncodedStateBytes {
            return state
        }
        var fallback = state
        fallback.artworkData = nil
        return fallback
    }

    /// Applies queued work one item at a time. Only one task runs this loop at
    /// a time (guarded by `isDraining`). While it awaits ActivityKit, newer
    /// `update` calls overwrite `pendingState`, so intermediate lyric lines are
    /// skipped instead of queued up.
    private func drain() async {
        while true {
            let work = takePendingWork()
            if work.idle { return }

            if work.stop {
                await endAll()
            }
            if let state = work.state {
                await apply(state)
            }
        }
    }

    /// Takes the latest queued work under the lock. Kept synchronous so the
    /// async worker never touches `NSLock` directly (its `lock()`/`unlock()`
    /// are unavailable from async contexts).
    private func takePendingWork() -> (
        stop: Bool,
        state: LiveLyricsAttributes.ContentState?,
        idle: Bool
    ) {
        lock.lock()
        defer { lock.unlock() }
        let stopRequested = pendingStop
        let state = pendingState
        pendingStop = false
        pendingState = nil
        if !stopRequested && state == nil {
            isDraining = false
            return (false, nil, true)
        }
        return (stopRequested, state, false)
    }

    private func apply(_ state: LiveLyricsAttributes.ContentState) async {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        let activities = Activity<LiveLyricsAttributes>.activities
        if let current = activities.first {
            // Never keep more than one lyric activity, even if a previous
            // launch or an interrupted end left extras behind.
            for duplicate in activities.dropFirst() {
                await duplicate.end(nil, dismissalPolicy: .immediate)
            }
            await current.update(ActivityContent(state: state, staleDate: nil))
            return
        }

        do {
            let content = ActivityContent(state: state, staleDate: nil)
            _ = try Activity<LiveLyricsAttributes>.request(
                attributes: LiveLyricsAttributes(startedAt: Date()),
                content: content,
                pushType: nil
            )
        } catch {
            // Live Activities are disabled in Settings, or the request was
            // rejected (for example while the app is in the background).
            // The next update() retries, so no persistent error state is
            // needed here.
        }
    }

    private func endAll() async {
        for activity in Activity<LiveLyricsAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
