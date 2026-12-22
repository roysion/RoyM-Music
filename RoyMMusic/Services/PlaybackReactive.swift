import Foundation
import Combine
import CoreGraphics

/// High-frequency playback values are deliberately kept out of
/// `PlaybackController`. Views that only need play/pause, queue or track state
/// must not invalidate several times per second; the player screen and mini
/// player observe these small stores instead.
@MainActor
final class PlaybackClock: ObservableObject {
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
}

@MainActor
final class PlaybackVisualizerStore: ObservableObject {
    @Published var levels: [CGFloat] = Array(
        repeating: 0,
        count: AudioVisualizerAnalyzer.bandCount
    )
}
