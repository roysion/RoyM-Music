import SwiftUI
import UIKit

enum ShareCardError: LocalizedError {
    case renderFailed

    var errorDescription: String? {
        switch self {
        case .renderFailed:
            return "无法生成分享卡片，请稍后重试"
        }
    }
}

/// Builds and shares the branded song card.
///
/// Flow: resolve local/downloaded artwork without network first, then race a
/// short `ImageCache` fetch for remote artwork, render the card with
/// `ImageRenderer` (a gradient placeholder when nothing loaded), and finally
/// present `UIActivityViewController`. The menu action spawns this from a
/// `Task`, so the menu closes immediately and nothing blocks it.
enum ShareCardPresenter {
    /// Remote cover fetch budget before falling back to the gradient placeholder.
    private static let remoteCoverTimeout: TimeInterval = 2.5
    /// Small yield so the source menu has fully dismissed before presentation.
    private static let menuDismissDelay: UInt64 = 250_000_000

    @MainActor
    static func share(track: Track) async throws {
        let cover = await loadCover(for: track)
        guard let image = render(track: track, cover: cover) else {
            throw ShareCardError.renderFailed
        }
        try? await Task.sleep(nanoseconds: menuDismissDelay)
        try SharePresenter.present(image: image)
    }

    /// Renders the card at 3× (1080 × 1440 px for the 360 × 480 pt layout).
    @MainActor
    static func render(track: Track, cover: UIImage?) -> UIImage? {
        let card = ShareCardView(track: track, cover: cover)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3
        renderer.isOpaque = true
        renderer.proposedSize = ProposedViewSize(
            width: ShareCardView.size.width,
            height: ShareCardView.size.height
        )
        return renderer.uiImage
    }

    // MARK: - Cover resolution

    private static func loadCover(for track: Track) async -> UIImage? {
        // Bundled demo covers are resolved synchronously from the asset catalog.
        if let assetName = track.coverAssetName, let image = UIImage(named: assetName) {
            return image
        }

        // Downloaded covers live next to the audio in the downloads directory.
        if let localCover = track.localCoverFile, !localCover.isEmpty {
            let url = DiskStore.downloadsDirectory.appendingPathComponent(localCover)
            if let image = UIImage(contentsOfFile: url.path) {
                return image
            }
        }

        // Remote artwork: use the shared cache, but never wait more than the
        // small budget above — the gradient placeholder is the fallback.
        if let url = track.coverImageURL {
            return await loadRemoteCover(url)
        }
        return nil
    }

    private static func loadRemoteCover(_ url: URL) async -> UIImage? {
        let timeout = remoteCoverTimeout
        return await withTaskGroup(of: UIImage?.self) { group in
            group.addTask {
                await ImageCache.shared.image(for: url)
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
