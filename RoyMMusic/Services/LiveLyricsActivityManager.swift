import Foundation
import ActivityKit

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

    private let lock = NSLock()
    private var pendingState: LiveLyricsAttributes.ContentState?
    private var pendingStop = false
    private var isDraining = false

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
    ///     string when the track has no lyrics; the Lock Screen then falls
    ///     back to the track title.
    ///   - nextLine: The following lyric line, or an empty string.
    ///   - progress: Optional normalized playback progress in `0...1`. Values
    ///     outside that range are clamped. Omit it to hide the progress bar.
    ///   - isPlaying: Whether audio is currently playing.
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
        isPlaying: Bool = true
    ) {
        let state = LiveLyricsAttributes.ContentState(
            trackTitle: trackTitle,
            artist: artist,
            currentLine: currentLine,
            nextLine: nextLine,
            progress: progress.map { min(max($0, 0), 1) },
            isPlaying: isPlaying,
            updatedAt: Date()
        )
        enqueue(state)
    }

    /// Ends every lyric Live Activity for this app immediately and cancels any
    /// update that has not been applied yet. Safe to call when nothing is
    /// showing.
    func stop() {
        lock.lock()
        pendingState = nil
        pendingStop = true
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

    private func enqueue(_ state: LiveLyricsAttributes.ContentState) {
        lock.lock()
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
