import Foundation
import UIKit
import UniformTypeIdentifiers

/// Plain-text companion for a rendered share card.
///
/// The image carries the visual card, while this activity item gives text-aware
/// share targets (Messages, Mail, Notes, copy, …) the song title, artist and
/// RoyM subtitle, and supplies the subject line used by Mail. The image itself
/// stays a plain `UIImage` item so image-only targets such as "Save Image" keep
/// working unchanged.
final class ShareCardTextItem: NSObject, UIActivityItemSource {
    let text: String
    let subject: String

    init(text: String, subject: String) {
        self.text = text
        self.subject = subject
        super.init()
    }

    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any {
        text
    }

    func activityViewController(
        _ activityViewController: UIActivityViewController,
        itemForActivityType activityType: UIActivity.ActivityType?
    ) -> Any? {
        text
    }

    func activityViewController(
        _ activityViewController: UIActivityViewController,
        subjectForActivityType activityType: UIActivity.ActivityType?
    ) -> String {
        subject
    }

    func activityViewController(
        _ activityViewController: UIActivityViewController,
        dataTypeIdentifierForActivityType activityType: UIActivity.ActivityType?
    ) -> String {
        UTType.plainText.identifier
    }
}

enum SharePresentationError: LocalizedError {
    case noActiveWindow

    var errorDescription: String? {
        switch self {
        case .noActiveWindow:
            return String(localized: "无法打开分享菜单，请返回应用后重试")
        }
    }
}

enum SharePresenter {
    /// Presents the system share sheet for an exported audio file. Keeps the
    /// existing "分享 / 导出" behavior unchanged.
    @MainActor
    static func present(fileURL: URL) throws {
        try present(items: [fileURL])
    }

    /// Presents the system share sheet for a rendered share card image.
    @MainActor
    static func present(image: UIImage) throws {
        try present(items: [image])
    }

    /// Presents a rendered share card image together with its localized
    /// title/artist/subtitle text item.
    @MainActor
    static func present(image: UIImage, textItem: ShareCardTextItem) throws {
        try present(items: [image, textItem])
    }

    /// Presents the system share sheet from the top-most view controller so it
    /// also works while a SwiftUI sheet or the full-screen player is visible.
    @MainActor
    static func present(items: [Any]) throws {
        guard !items.isEmpty else { return }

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
            activityItems: items,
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
