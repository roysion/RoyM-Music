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

/// Share-card copy language. The app has no in-app language setting, so this
/// follows the user's preferred system language and falls back to Simplified
/// Chinese (the app's base language). This is intentionally a tiny,
/// card-scoped mapping rather than a full localization system.
enum ShareCardLanguage {
    case simplifiedChinese
    case traditionalChinese
    case english

    static func current(
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> ShareCardLanguage {
        guard let preferred = preferredLanguages.first else {
            return .simplifiedChinese
        }
        let tag = preferred
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        if tag == "en" || tag.hasPrefix("en-") {
            return .english
        }
        if tag.hasPrefix("zh-hant")
            || tag.hasPrefix("zh-tw")
            || tag.hasPrefix("zh-hk")
            || tag.hasPrefix("zh-mo") {
            return .traditionalChinese
        }
        return .simplifiedChinese
    }
}

/// Title/artist/subtitle strings shared with text-aware share targets and used
/// for the card's accessibility label. The rendered card artwork itself keeps
/// its existing Simplified Chinese design.
enum ShareCardCopy {
    static func shareText(
        title: String,
        artist: String,
        language: ShareCardLanguage
    ) -> String {
        let credit = displayCredit(title: title, artist: artist, language: language)
        return "\(credit)\n\(brandName(language)) · \(tagline(language))"
    }

    static func subject(
        title: String,
        artist: String,
        language: ShareCardLanguage
    ) -> String {
        "\(displayCredit(title: title, artist: artist, language: language)) · \(brandName(language))"
    }

    static func imageAccessibilityLabel(
        title: String,
        artist: String,
        language: ShareCardLanguage
    ) -> String {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        switch language {
        case .english:
            return artist.isEmpty
                ? "Song share card: \(title)"
                : "Song share card: \(title) by \(artist)"
        case .simplifiedChinese, .traditionalChinese:
            return artist.isEmpty
                ? "歌曲分享卡片：\(title)"
                : "歌曲分享卡片：\(title)，\(artist)"
        }
    }

    private static func brandName(_ language: ShareCardLanguage) -> String {
        switch language {
        case .simplifiedChinese:
            return "RoyM音乐"
        case .traditionalChinese:
            return "RoyM 音樂"
        case .english:
            return "RoyM Music"
        }
    }

    private static func tagline(_ language: ShareCardLanguage) -> String {
        switch language {
        case .simplifiedChinese:
            return "把喜欢的音乐留在身边"
        case .traditionalChinese:
            return "把喜歡的音樂留在身邊"
        case .english:
            return "Keep the music you love close"
        }
    }

    private static func displayCredit(
        title: String,
        artist: String,
        language: ShareCardLanguage
    ) -> String {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        switch language {
        case .simplifiedChinese, .traditionalChinese:
            return artist.isEmpty ? "《\(title)》" : "《\(title)》— \(artist)"
        case .english:
            return artist.isEmpty ? "“\(title)”" : "“\(title)” — \(artist)"
        }
    }
}

/// Builds and shares the branded song card.
///
/// Flow: resolve local/downloaded artwork without network first, then race a
/// short `ImageCache` fetch for remote artwork, render the card with
/// `ImageRenderer` (a gradient placeholder when nothing loaded), and finally
/// present `UIActivityViewController` with the image plus a localized text
/// companion. The menu action spawns this from a `Task`, so the menu closes
/// immediately and nothing blocks it.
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
        let language = ShareCardLanguage.current()
        let textItem = ShareCardTextItem(
            text: ShareCardCopy.shareText(
                title: track.title,
                artist: track.artist,
                language: language
            ),
            subject: ShareCardCopy.subject(
                title: track.title,
                artist: track.artist,
                language: language
            )
        )
        try? await Task.sleep(nanoseconds: menuDismissDelay)
        try SharePresenter.present(image: image, textItem: textItem)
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
        guard let image = renderer.uiImage else { return nil }
        image.accessibilityLabel = ShareCardCopy.imageAccessibilityLabel(
            title: track.title,
            artist: track.artist,
            language: ShareCardLanguage.current()
        )
        return image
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
