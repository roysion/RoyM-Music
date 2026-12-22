import SwiftUI
import UIKit

/// Installs a standard iOS left-edge pan gesture on the hosting controller so
/// the full-screen player can be dragged back with a left-to-right swipe.
/// Unlike a simple "recognized" callback, this reports continuous progress so
/// the SwiftUI player can track the finger and spring back below the threshold.
/// The gesture is left-edge only and recognizes simultaneously with other
/// gestures, so it does not block the player's vertical track swipe, the
/// progress slider or lyric scrolling.
struct EdgeSwipeBack: UIViewControllerRepresentable {
    let isEnabled: Bool
    let onChanged: (_ translation: CGFloat, _ progress: CGFloat) -> Void
    let onEnded: (_ shouldDismiss: Bool) -> Void

    func makeUIViewController(context: Context) -> EdgeSwipeController {
        let controller = EdgeSwipeController()
        controller.onChanged = onChanged
        controller.onEnded = onEnded
        controller.isSwipeEnabled = isEnabled
        return controller
    }

    func updateUIViewController(_ controller: EdgeSwipeController, context: Context) {
        controller.onChanged = onChanged
        controller.onEnded = onEnded
        controller.isSwipeEnabled = isEnabled
    }

    final class EdgeSwipeController: UIViewController {
        var onChanged: ((CGFloat, CGFloat) -> Void)?
        var onEnded: ((Bool) -> Void)?
        var isSwipeEnabled = true {
            didSet { edgeGesture?.isEnabled = isSwipeEnabled }
        }

        private var edgeGesture: UIScreenEdgePanGestureRecognizer?

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            installGesture(on: parent)
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            installGesture(on: parent)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            removeGesture()
        }

        private func installGesture(on parent: UIViewController?) {
            guard edgeGesture == nil, let parent else { return }
            let gesture = UIScreenEdgePanGestureRecognizer(
                target: self,
                action: #selector(handleEdgePan(_:))
            )
            gesture.edges = .left
            gesture.cancelsTouchesInView = false
            gesture.delegate = self
            gesture.isEnabled = isSwipeEnabled
            parent.view.addGestureRecognizer(gesture)
            edgeGesture = gesture
        }

        private func removeGesture() {
            if let edgeGesture {
                edgeGesture.view?.removeGestureRecognizer(edgeGesture)
            }
            edgeGesture = nil
        }

        /// Distance at which the swipe is considered committed. Mirrors the
        /// card swipe threshold's feel while scaling with the screen width.
        private func commitThreshold(for width: CGFloat) -> CGFloat {
            max(72, width * 0.30)
        }

        @objc private func handleEdgePan(_ gesture: UIScreenEdgePanGestureRecognizer) {
            guard isSwipeEnabled, let hostView = gesture.view else { return }
            let width = max(hostView.bounds.width, 1)
            let threshold = commitThreshold(for: width)
            let translation = gesture.translation(in: hostView)
            let horizontal = translation.x
            let vertical = translation.y
            // Ignore mostly-vertical swipes that happen to begin at the edge;
            // those are left to the center card's next/previous gesture.
            let isHorizontal = horizontal > abs(vertical) * 0.8

            switch gesture.state {
            case .changed:
                guard isHorizontal else { return }
                onChanged?(horizontal, horizontal / threshold)

            case .ended:
                let velocity = gesture.velocity(in: hostView)
                let shouldDismiss = isHorizontal && (
                    horizontal >= threshold
                        || (velocity.x >= 900 && horizontal >= 24)
                )
                onEnded?(shouldDismiss)

            case .cancelled, .failed:
                onEnded?(false)

            default:
                break
            }
        }
    }
}

extension EdgeSwipeBack.EdgeSwipeController: UIGestureRecognizerDelegate {
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}
