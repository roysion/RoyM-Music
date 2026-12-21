import Foundation
import Combine

enum DownloadError: LocalizedError {
    case notDownloadable
    case alreadyDownloaded
    case alreadyDownloading
    case badResponse

    var errorDescription: String? {
        switch self {
        case .notDownloadable:
            return "只有线上音源的歌曲可以下载，内置与本地曲目已经离线可用。"
        case .alreadyDownloaded:
            return "这首歌已经下载过了。"
        case .alreadyDownloading:
            return "这首歌正在下载中。"
        case .badResponse:
            return "服务器没有返回有效的音频文件。"
        }
    }
}

@MainActor
final class DownloadManager: ObservableObject {
    @Published private(set) var items: [DownloadedTrack] = []
    @Published private(set) var activeIDs: Set<String> = []

    private let registry: SourceRegistry
    private let settings: SettingsStore

    init(registry: SourceRegistry, settings: SettingsStore) {
        self.registry = registry
        self.settings = settings
        if let saved = DiskStore.load([DownloadedTrack].self, from: "downloads.json") {
            items = saved
        }
    }

    var totalBytes: Int64 {
        items.reduce(0) { $0 + $1.fileSize }
    }

    func downloadedItem(for track: Track) -> DownloadedTrack? {
        items.first { $0.id == track.identityKey }
    }

    func isDownloaded(_ track: Track) -> Bool {
        downloadedItem(for: track) != nil
    }

    func isDownloading(_ track: Track) -> Bool {
        activeIDs.contains(track.identityKey)
    }

    func fileURL(for item: DownloadedTrack) -> URL {
        DiskStore.downloadsDirectory.appendingPathComponent(item.fileName)
    }

    func download(_ track: Track) async throws {
        guard track.kind == .remote else { throw DownloadError.notDownloadable }
        guard !isDownloaded(track) else { throw DownloadError.alreadyDownloaded }
        let identity = track.identityKey
        guard !activeIDs.contains(identity) else { throw DownloadError.alreadyDownloading }

        activeIDs.insert(identity)
        defer { activeIDs.remove(identity) }

        let resolved = try await registry.resolveRemote(
            track: track,
            preferredQuality: settings.settings.preferredQuality
        )

        var request = URLRequest(url: resolved.url)
        request.timeoutInterval = 120
        for (key, value) in resolved.headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        let (temporaryURL, response) = try await URLSession.shared.download(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw DownloadError.badResponse
        }

        let fileExtension = DownloadManager.fileExtension(for: http, url: resolved.url)
        let fileName = "\(UUID().uuidString).\(fileExtension)"
        let destination = DiskStore.downloadsDirectory.appendingPathComponent(fileName)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temporaryURL, to: destination)

        let attributes = try? FileManager.default.attributesOfItem(atPath: destination.path)
        let fileSize = (attributes?[.size] as? NSNumber)?.int64Value ?? 0

        let offlineTrack = Track(
            id: "downloaded::\(UUID().uuidString)",
            title: track.title,
            artist: track.artist,
            album: track.album,
            duration: track.duration,
            coverURL: track.coverImageURL?.absoluteString ?? track.coverURL,
            coverAssetName: track.coverAssetName,
            kind: .downloaded,
            sourceID: nil,
            remoteID: nil,
            resource: fileName,
            qualities: resolved.quality.map { [$0] } ?? [],
            alternates: []
        )
        let item = DownloadedTrack(
            track: offlineTrack,
            fileName: fileName,
            quality: resolved.quality,
            downloadedAt: Date(),
            fileSize: fileSize
        )
        items.insert(item, at: 0)
        persist()
    }

    func delete(_ item: DownloadedTrack) {
        DiskStore.removeFile(at: fileURL(for: item))
        items.removeAll { $0.id == item.id }
        persist()
    }

    func clearAll() {
        for item in items {
            DiskStore.removeFile(at: fileURL(for: item))
        }
        items = []
        persist()
    }

    func reset() {
        clearAll()
        DiskStore.remove("downloads.json")
    }

    private func persist() {
        DiskStore.save(items, to: "downloads.json")
    }

    private static func fileExtension(for response: HTTPURLResponse, url: URL) -> String {
        let allowed: Set<String> = ["mp3", "m4a", "flac", "wav", "aac", "ogg", "opus", "mp4"]
        let fromPath = url.pathExtension.lowercased()
        if allowed.contains(fromPath) { return fromPath }

        let mime = response.mimeType?.lowercased() ?? ""
        if mime.contains("mpeg") || mime.contains("mp3") { return "mp3" }
        if mime.contains("flac") { return "flac" }
        if mime.contains("wav") { return "wav" }
        if mime.contains("aac") { return "aac" }
        if mime.contains("ogg") || mime.contains("opus") { return "ogg" }
        if mime.contains("mp4") || mime.contains("m4a") { return "m4a" }
        return "mp3"
    }
}
