import SwiftUI
import UIKit

/// Installs a standard iOS left-edge pan gesture on the hosting controller so
/// the full-screen player can be dismissed with a left-to-right swipe without
/// interfering with the player's vertical gesture, sliders or lyric scrolling.
struct EdgeSwipeBack: UIViewControllerRepresentable {
    let onSwipe: () -> Void

    func makeUIViewController(context: Context) -> EdgeSwipeController {
        let controller = EdgeSwipeController()
        controller.onSwipe = onSwipe
        return controller
    }

    func updateUIViewController(_ controller: EdgeSwipeController, context: Context) {
        controller.onSwipe = onSwipe
    }

    final class EdgeSwipeController: UIViewController {
        var onSwipe: (() -> Void)?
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
            parent.view.addGestureRecognizer(gesture)
            edgeGesture = gesture
        }

        private func removeGesture() {
            if let edgeGesture {
                edgeGesture.view?.removeGestureRecognizer(edgeGesture)
            }
            edgeGesture = nil
        }

        @objc private func handleEdgePan(_ gesture: UIScreenEdgePanGestureRecognizer) {
            guard gesture.state == .recognized else { return }
            onSwipe?()
        }
    }
}
