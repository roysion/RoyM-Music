import SwiftUI
import UIKit

/// Installs a standard iOS left-edge pan gesture on the player's full-screen
/// presentation so it can be dragged back with a left-to-right swipe.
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
        controller.installOrUpdateGesture()
    }

    final class EdgeSwipeController: UIViewController {
        var onChanged: ((CGFloat, CGFloat) -> Void)?
        var onEnded: ((Bool) -> Void)?
        var isSwipeEnabled = true {
            didSet { edgeGesture?.isEnabled = isSwipeEnabled }
        }

        private var edgeGesture: UIScreenEdgePanGestureRecognizer?

        override func loadView() {
            let host = HostingView()
            host.onMoveToWindow = { [weak self] in
                self?.windowAvailabilityChanged()
            }
            view = host
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            installOrUpdateGesture()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            installOrUpdateGesture()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            removeGesture()
        }

        /// The representable's own view is only the player's background, so
        /// installing on it would never see touches that land on the controls.
        /// Walk up to the full-screen controller that actually presents the
        /// player; if SwiftUI has not attached it yet, fall back to the window
        /// (which always spans the screen) and re-target once attached.
        private var preferredGestureHost: UIView? {
            if let presentedHost = presentedAncestor()?.view {
                return presentedHost
            }
            // SwiftUI sometimes hosts representables outside the parent-view
            // chain. The root controller's first presentation is the player's
            // own full-screen cover, so using its view still keeps the gesture
            // below any sheet presented from the player.
            if let coverHost = view.window?.rootViewController?.presentedViewController?.view {
                return coverHost
            }
            if let window = view.window {
                return window
            }
            return parent?.view
        }

        /// The highest ancestor that is itself presented is the player's
        /// full-screen hosting controller. Installing there keeps the gesture
        /// scoped to this presentation instead of intercepting sheets shown
        /// above the player.
        private func presentedAncestor() -> UIViewController? {
            var candidate = parent
            var presented: UIViewController?
            while let controller = candidate {
                if controller.presentingViewController != nil {
                    presented = controller
                }
                candidate = controller.parent
            }
            return presented
        }

        func installOrUpdateGesture() {
            guard let host = preferredGestureHost else { return }
            if let gesture = edgeGesture {
                if gesture.view === host {
                    gesture.isEnabled = isSwipeEnabled
                    return
                }
                gesture.view?.removeGestureRecognizer(gesture)
                edgeGesture = nil
            }

            let gesture = UIScreenEdgePanGestureRecognizer(
                target: self,
                action: #selector(handleEdgePan(_:))
            )
            gesture.edges = .left
            gesture.cancelsTouchesInView = false
            gesture.delegate = self
            gesture.isEnabled = isSwipeEnabled
            host.addGestureRecognizer(gesture)
            edgeGesture = gesture
        }

        private func removeGesture() {
            if let edgeGesture {
                edgeGesture.view?.removeGestureRecognizer(edgeGesture)
            }
            edgeGesture = nil
        }

        private func windowAvailabilityChanged() {
            if view.window == nil {
                removeGesture()
            } else {
                installOrUpdateGesture()
            }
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

        /// Reports window transitions even when SwiftUI does not forward
        /// appearance callbacks to a representable embedded in `.background`.
        private final class HostingView: UIView {
            var onMoveToWindow: (() -> Void)?

            override func didMoveToWindow() {
                super.didMoveToWindow()
                onMoveToWindow?()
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
