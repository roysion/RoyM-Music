import Foundation
import UIKit

enum SharePresentationError: LocalizedError {
    case noActiveWindow

    var errorDescription: String? {
        switch self {
        case .noActiveWindow:
            return "无法打开分享菜单，请返回应用后重试"
        }
    }
}

enum SharePresenter {
    /// Presents the system share sheet from the top-most view controller so it
    /// also works while a SwiftUI sheet or the full-screen player is visible.
    @MainActor
    static func present(fileURL: URL) throws {
        let allScenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScenes = allScenes.filter { $0.activationState == .foregroundActive }
        let windows = (activeScenes.isEmpty ? allScenes : activeScenes).flatMap { $0.windows }

        guard let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first,
              var presenter = window.rootViewController else {
            throw SharePresentationError.noActiveWindow
        }

        while let presented = presenter.presentedViewController, !presented.isBeingDismissed {
            presenter = presented
        }
        guard presenter.presentedViewController == nil else {
            throw SharePresentationError.noActiveWindow
        }

        let controller = UIActivityViewController(
            activityItems: [fileURL],
            applicationActivities: nil
        )
        if let popover = controller.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(
                x: presenter.view.bounds.midX,
                y: presenter.view.bounds.midY,
                width: 0,
                height: 0
            )
            popover.permittedArrowDirections = []
        }
        presenter.present(controller, animated: true)
    }
}
