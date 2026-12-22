import Foundation

/// Describes files that can be removed (preview) or were removed (result) by the
/// storage manager. Audio files and resume data are counted separately so the UI
/// can explain exactly what happened without exposing raw paths.
struct StorageCleanupSummary: Equatable, Sendable {
    var fileCount: Int = 0
    var bytes: Int64 = 0
    var resumeFileCount: Int = 0
    var resumeBytes: Int64 = 0

    var totalCount: Int { fileCount + resumeFileCount }
    var totalBytes: Int64 { bytes + resumeBytes }
    var isEmpty: Bool { totalCount == 0 }

    mutating func add(_ other: StorageCleanupSummary) {
        fileCount += other.fileCount
        bytes += other.bytes
        resumeFileCount += other.resumeFileCount
        resumeBytes += other.resumeBytes
    }

    static func + (lhs: StorageCleanupSummary, rhs: StorageCleanupSummary) -> StorageCleanupSummary {
        var result = lhs
        result.add(rhs)
        return result
    }
}

/// Safe file-inspection and stale-file helpers shared by `DownloadManager`,
/// `LibraryStore` and the storage management screen. Stale cleanup only ever
/// removes files that are not referenced by library records; it never touches
/// active downloads (those live in URLSession's temporary directory).
enum StorageMaintenance {
    static func fileSize(at url: URL) -> Int64 {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true else {
            return 0
        }
        return Int64(values.fileSize ?? 0)
    }

    static func totalBytes(for urls: [URL]) -> Int64 {
        urls.reduce(0) { $0 + fileSize(at: $1) }
    }

    static func regularFiles(in directory: URL) -> [URL] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: []
        ) else {
            return []
        }
        return urls.filter { url in
            (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        }
    }

    static func directoryBytes(at directory: URL) -> Int64 {
        totalBytes(for: regularFiles(in: directory))
    }

    /// Files in `directory` whose names are not in `keeping`. Only regular
    /// files are considered; nested directories are ignored on purpose.
    static func staleFiles(in directory: URL, keeping names: Set<String>) -> [URL] {
        regularFiles(in: directory).filter { !names.contains($0.lastPathComponent) }
    }

    static func cleanupPreview(in directory: URL, keeping names: Set<String>) -> StorageCleanupSummary {
        let urls = staleFiles(in: directory, keeping: names)
        return StorageCleanupSummary(fileCount: urls.count, bytes: totalBytes(for: urls))
    }

    @discardableResult
    static func cleanupStaleFiles(in directory: URL, keeping names: Set<String>) -> StorageCleanupSummary {
        let urls = staleFiles(in: directory, keeping: names)
        var summary = StorageCleanupSummary()
        for url in urls {
            let size = fileSize(at: url)
            do {
                try FileManager.default.removeItem(at: url)
                summary.fileCount += 1
                summary.bytes += size
            } catch {
                // Leave the file in place; it will be reported again next time.
                continue
            }
        }
        return summary
    }
}
