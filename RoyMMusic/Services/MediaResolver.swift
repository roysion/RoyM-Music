import Foundation

enum MediaResolverError: LocalizedError {
    case resourceMissing
    case fileMissing

    var errorDescription: String? {
        switch self {
        case .resourceMissing:
            return String(localized: "音频文件缺失，请重新构建应用或重新导入。")
        case .fileMissing:
            return String(localized: "本地音频文件已不存在，请重新导入。")
        }
    }
}

/// Turns a `Track` into a playable URL, preferring offline files over network resolution.
@MainActor
final class MediaResolver {
    private let registry: SourceRegistry
    private let downloads: DownloadManager
    private let demo: DemoLibrary

    init(registry: SourceRegistry, downloads: DownloadManager, demo: DemoLibrary = .shared) {
        self.registry = registry
        self.downloads = downloads
        self.demo = demo
    }

    func resolve(
        track: Track,
        preferredQuality: AudioQuality,
        allowSynthesis: Bool = true
    ) async throws -> ResolvedPlayback {
        switch track.kind {
        case .demo:
            guard let url = demo.audioURL(for: track) else {
                throw MediaResolverError.resourceMissing
            }
            return ResolvedPlayback(url: url, quality: nil, sourceName: SourceRegistry.builtinSourceName, headers: [:])

        case .local:
            guard let resource = track.resource else { throw MediaResolverError.resourceMissing }
            let url = DiskStore.localMusicDirectory.appendingPathComponent(resource)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw MediaResolverError.fileMissing
            }
            return ResolvedPlayback(
                url: url,
                quality: nil,
                sourceName: String(localized: "本地音乐"),
                headers: [:]
            )

        case .downloaded:
            guard let resource = track.resource else { throw MediaResolverError.resourceMissing }
            let url = DiskStore.downloadsDirectory.appendingPathComponent(resource)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw MediaResolverError.fileMissing
            }
            return ResolvedPlayback(
                url: url,
                quality: track.qualities.first,
                sourceName: String(localized: "离线下载"),
                headers: [:]
            )

        case .remote:
            if let item = downloads.downloadedItem(for: track) {
                let url = downloads.fileURL(for: item)
                if FileManager.default.fileExists(atPath: url.path) {
                    return ResolvedPlayback(
                        url: url,
                        quality: item.quality,
                        sourceName: String(localized: "离线下载"),
                        headers: [:]
                    )
                }
            }
            return try await registry.resolveRemote(
                track: track,
                preferredQuality: preferredQuality,
                allowSynthesis: allowSynthesis
            )
        }
    }
}
