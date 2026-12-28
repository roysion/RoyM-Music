import SwiftUI
import Foundation

/// Metrics shared by the player's swipe gestures.
enum PlayerGestureMetrics {
    static let minimumDragDistance: CGFloat = 24
    static let minimumCommitDistance: CGFloat = 28
    static let verticalCommitDistance: CGFloat = 88
    static let horizontalCommitDistance: CGFloat = 88
    static let verticalFlickDistance: CGFloat = 160
    static let horizontalFlickDistance: CGFloat = 160
    static let dismissVerticalCommitDistance: CGFloat = 96
    static let dismissVerticalFlickDistance: CGFloat = 180
    static let maxCardDrag: CGFloat = 320
    static let pendingDirectionLifetime: TimeInterval = 1.5

    /// Width of the strip along the left screen edge that starts a dismiss
    /// drag. The player content is horizontally inset by 24pt, so this strip
    /// contains no slider, artwork, button, or lyric touch target.
    static let leftEdgeWidth: CGFloat = 20
    /// The edge gesture has no need to wait for the larger card-swipe
    /// threshold; iOS screen-edge gestures begin as soon as the finger moves.
    static let edgeMinimumDragDistance: CGFloat = 10

    static func isLeftEdgeStart(_ x: CGFloat) -> Bool {
        x >= 0 && x <= leftEdgeWidth
    }
}

/// Left-edge swipe-back for the full-screen player.
///
/// This is intentionally a plain SwiftUI drag gesture with an explicit
/// "started in the left strip" check, rather than a
/// `UIScreenEdgePanGestureRecognizer`. UIKit's screen-edge recognizer only
/// begins for touches the system has tagged as edge touches, and XCUITest's
/// synthesized touches carry no such tag even when they start at x = 0. That
/// made the feature impossible to trigger from UI tests (and forced the UI test
/// to work around a gesture that never began). A plain drag gives the same
/// user-facing behavior: only touches that begin in the left strip move the
/// player, and because it is installed simultaneously with the content it
/// does not block the scrubber, lyric scrolling, artwork tap, or buttons.
///
/// The gesture must be attached to the player's root view with `.global`
/// coordinates, because the player itself moves as the drag progresses.
struct EdgeSwipeBack: ViewModifier {
    let isEnabled: Bool
    let onChanged: (_ translation: CGFloat, _ progress: CGFloat) -> Void
    let onEnded: (_ shouldDismiss: Bool) -> Void

    func body(content: Content) -> some View {
        content.simultaneousGesture(edgeGesture)
    }

    private var edgeGesture: some Gesture {
        DragGesture(
            minimumDistance: PlayerGestureMetrics.edgeMinimumDragDistance,
            coordinateSpace: .global
        )
        .onChanged { value in
            guard isEnabled,
                  PlayerGestureMetrics.isLeftEdgeStart(value.startLocation.x) else { return }
            let horizontal = value.translation.width
            let vertical = abs(value.translation.height)
            // A mostly-vertical swipe that happens to begin at the edge is a
            // lyric scroll or track change, not a dismissal.
            guard horizontal > 0, horizontal > vertical * 0.8 else { return }
            onChanged(
                horizontal,
                horizontal / PlayerGestureMetrics.horizontalCommitDistance
            )
        }
        .onEnded { value in
            guard isEnabled,
                  PlayerGestureMetrics.isLeftEdgeStart(value.startLocation.x) else { return }
            let horizontal = value.translation.width
            let vertical = abs(value.translation.height)
            let predicted = value.predictedEndTranslation.width
            let isHorizontal = horizontal > 0 && horizontal > vertical * 0.8
            let shouldDismiss = isHorizontal && (
                horizontal >= PlayerGestureMetrics.horizontalCommitDistance
                    || (
                        predicted >= PlayerGestureMetrics.horizontalFlickDistance
                            && horizontal >= PlayerGestureMetrics.minimumCommitDistance
                    )
            )
            onEnded(shouldDismiss)
        }
    }
}
