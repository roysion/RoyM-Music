import SwiftUI
import UIKit

enum ArtworkPalette {
    private static let sets: [[UInt32]] = [
        [0xFF6B8B, 0x8B5CF6],
        [0x38BDF8, 0x4F46E5],
        [0xFB923C, 0xF43F5E],
        [0x34D399, 0x0D9488],
        [0xA78BFA, 0x6D28D9],
        [0xFACC15, 0xF97316],
        [0x2DD4BF, 0x2563EB],
        [0xF472B6, 0x7C3AED]
    ]

    static func colors(for seed: String) -> [Color] {
        var hash = 0
        for scalar in seed.unicodeScalars {
            hash = (hash &* 31 &+ Int(scalar.value)) & 0x7FFF_FFFF
        }
        let pair = sets[hash % sets.count]
        return [Color(uiColor: UIColor(hex: pair[0])), Color(uiColor: UIColor(hex: pair[1]))]
    }
}

struct ArtworkImage: View {
    let track: Track

    var body: some View {
        if let assetName = track.coverAssetName, let image = UIImage(named: assetName) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else if let localFile = track.localCoverFile, !localFile.isEmpty {
            let localURL = DiskStore.downloadsDirectory.appendingPathComponent(localFile)
            LocalArtworkView(
                url: localURL,
                remoteURL: track.coverImageURL,
                seed: track.identityKey
            )
            .id(localURL)
        } else if let url = track.coverImageURL {
            RemoteArtworkView(url: url, seed: track.identityKey)
                .id(url)
        } else {
            ArtworkPlaceholder(seed: track.identityKey)
        }
    }
}

struct ArtworkView: View {
    let track: Track
    let width: CGFloat
    let height: CGFloat
    let cornerRadius: CGFloat
    let shadow: Bool

    init(track: Track, size: CGFloat, cornerRadius: CGFloat? = nil, shadow: Bool = true) {
        self.track = track
        self.width = size
        self.height = size
        self.cornerRadius = cornerRadius ?? min(26, max(8, size * 0.15))
        self.shadow = shadow
    }

    init(track: Track, width: CGFloat, height: CGFloat, cornerRadius: CGFloat, shadow: Bool = false) {
        self.track = track
        self.width = width
        self.height = height
        self.cornerRadius = cornerRadius
        self.shadow = shadow
    }

    var body: some View {
        ArtworkImage(track: track)
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8)
            }
            .shadow(
                color: Color.black.opacity(shadow ? 0.24 : 0),
                radius: shadow ? min(34, max(8, height * 0.10)) : 0,
                x: 0,
                y: shadow ? min(18, max(4, height * 0.06)) : 0
            )
    }
}

private struct LocalArtworkView: View {
    private let url: URL
    private let remoteURL: URL?
    private let seed: String
    @State private var image: UIImage?
    @State private var didFail = false

    init(url: URL, remoteURL: URL?, seed: String) {
        self.url = url
        self.remoteURL = remoteURL
        self.seed = seed
        // Seed from the cache so scrolling never re-reads or re-decodes a
        // cover that is already in memory. Misses are filled asynchronously.
        _image = State(initialValue: ImageCache.shared.cachedLocalImage(for: url))
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if didFail, let remoteURL {
                RemoteArtworkView(url: remoteURL, seed: seed)
            } else {
                ArtworkPlaceholder(seed: seed)
            }
        }
        .task(id: url) {
            if let cached = ImageCache.shared.cachedLocalImage(for: url) {
                image = cached
                didFail = false
                return
            }
            image = nil
            didFail = false
            let loaded = await ImageCache.shared.localImage(for: url)
            guard !Task.isCancelled else { return }
            if let loaded {
                image = loaded
            } else {
                didFail = true
            }
        }
    }
}

struct RemoteArtworkView: View {
    let url: URL
    let seed: String
    @State private var image: UIImage?

    init(url: URL, seed: String) {
        self.url = url
        self.seed = seed
        _image = State(initialValue: ImageCache.shared.cachedImage(for: url))
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ArtworkPlaceholder(seed: seed)
            }
        }
        .task(id: url) {
            if let cached = ImageCache.shared.cachedImage(for: url) {
                image = cached
                return
            }
            image = nil
            let loaded = await ImageCache.shared.image(for: url)
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }
}

struct ArtworkPlaceholder: View {
    let seed: String

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            let colors = ArtworkPalette.colors(for: seed)
            ZStack {
                LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)

                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                Color.white.opacity(0.16),
                                Color.white.opacity(0)
                            ],
                            center: .center,
                            startRadius: 0,
                            endRadius: side * 0.425
                        )
                    )
                    .frame(width: side * 0.85, height: side * 0.85)
                    .offset(x: side * 0.28, y: -side * 0.25)

                Circle()
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: max(1, side * 0.01))
                    .frame(width: side * 0.64, height: side * 0.64)
                    .offset(x: -side * 0.22, y: side * 0.24)

                Image(systemName: "music.note")
                    .font(.system(size: max(12, side * 0.33), weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.9))
                    .shadow(color: Color.black.opacity(0.18), radius: side * 0.04, x: 0, y: side * 0.02)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
    }
}
