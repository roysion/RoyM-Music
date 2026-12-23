import UIKit
import Foundation
import ImageIO

/// In-memory artwork cache backed by the shared URL cache.
final class ImageCache {
    static let shared = ImageCache()

    /// Longest edge, in pixels, that artwork is decoded and cached at. Cards
    /// render at 60–180 pt and the full-screen player at roughly 350 pt, so
    /// 1024 px preserves Retina detail while bounding decode time and memory
    /// for the much larger original files served by some platforms.
    static let defaultMaxPixelSize = 1024

    private let cache = NSCache<NSString, UIImage>()
    private let session: URLSession

    private init() {
        cache.countLimit = 240
        cache.totalCostLimit = 96 * 1024 * 1024
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = URLCache.shared
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.timeoutIntervalForRequest = 15
        session = URLSession(configuration: configuration)
    }

    func image(for url: URL, maxPixelSize: Int = ImageCache.defaultMaxPixelSize) async -> UIImage? {
        let pixelSize = max(64, maxPixelSize)
        let key = remoteKey(for: url, maxPixelSize: pixelSize)
        if let cached = cache.object(forKey: key) { return cached }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                return nil
            }
            guard let image = await ImageDownsampler.image(
                fromData: data,
                maxPixelSize: pixelSize
            ) else {
                return nil
            }
            cache.setObject(image, forKey: key, cost: image.pixelCost)
            return image
        } catch {
            return nil
        }
    }

    /// Synchronous cache hit used while building a view body so an already
    /// decoded remote cover can be shown without a placeholder flash.
    func cachedImage(for url: URL, maxPixelSize: Int = ImageCache.defaultMaxPixelSize) -> UIImage? {
        cache.object(forKey: remoteKey(for: url, maxPixelSize: max(64, maxPixelSize)))
    }

    /// Synchronous cache hit used while building a view body so an already
    /// decoded local cover can be shown without a placeholder flash.
    func cachedLocalImage(for url: URL, maxPixelSize: Int = ImageCache.defaultMaxPixelSize) -> UIImage? {
        cache.object(forKey: localKey(for: url, maxPixelSize: max(64, maxPixelSize)))
    }

    /// Decodes a downloaded/local cover off the main thread at a bounded size.
    /// Covers live next to the audio in the downloads directory, so they are
    /// cached by path (their file names are immutable once written).
    func localImage(for url: URL, maxPixelSize: Int = ImageCache.defaultMaxPixelSize) async -> UIImage? {
        let pixelSize = max(64, maxPixelSize)
        let key = localKey(for: url, maxPixelSize: pixelSize)
        if let cached = cache.object(forKey: key) { return cached }
        guard let image = await ImageDownsampler.image(
            fromFileURL: url,
            maxPixelSize: pixelSize
        ) else {
            return nil
        }
        cache.setObject(image, forKey: key, cost: image.pixelCost)
        return image
    }

    func clear() {
        cache.removeAllObjects()
    }

    private func remoteKey(for url: URL, maxPixelSize: Int) -> NSString {
        "remote|\(maxPixelSize)|\(url.absoluteString)" as NSString
    }

    private func localKey(for url: URL, maxPixelSize: Int) -> NSString {
        "local|\(maxPixelSize)|\(url.path)" as NSString
    }
}

private extension UIImage {
    var pixelCost: Int {
        if let cgImage {
            return cgImage.bytesPerRow * cgImage.height
        }
        return Int(size.width * scale * size.height * scale * 4)
    }
}

/// Decodes image data (network or disk) on a background task. ImageIO produces
/// an already-downsampled, orientation-correct bitmap, so large original covers
/// never allocate a full-resolution decode buffer or decode lazily on the main
/// thread during scrolling.
private enum ImageDownsampler {
    static func image(fromData data: Data, maxPixelSize: Int) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            autoreleasepool {
                guard let source = CGImageSourceCreateWithData(
                    data as CFData,
                    [kCGImageSourceShouldCache: false] as CFDictionary
                ) else {
                    return UIImage(data: data)
                }
                return ImageDownsampler.thumbnail(from: source, maxPixelSize: maxPixelSize)
            }
        }.value
    }

    static func image(fromFileURL url: URL, maxPixelSize: Int) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            autoreleasepool {
                guard let source = CGImageSourceCreateWithURL(
                    url as CFURL,
                    [kCGImageSourceShouldCache: false] as CFDictionary
                ) else {
                    return UIImage(contentsOfFile: url.path)
                }
                return ImageDownsampler.thumbnail(from: source, maxPixelSize: maxPixelSize)
            }
        }.value
    }

    private static func thumbnail(from source: CGImageSource, maxPixelSize: Int) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(
            source,
            0,
            options as CFDictionary
        ) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}
