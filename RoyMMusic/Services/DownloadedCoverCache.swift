import Foundation
import UIKit

/// Stores a downloaded track's cover alongside its audio so the library and
/// now-playing screen can still show artwork while offline.
enum DownloadedCoverCache {
    static func cache(coverURL: String?) async -> String? {
        guard let raw = coverURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let url = URL(string: raw) else {
            return nil
        }

        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            if let http = response as? HTTPURLResponse,
               !(200..<300).contains(http.statusCode) {
                return nil
            }
            guard !data.isEmpty, UIImage(data: data) != nil else { return nil }

            let fileName = "cover_\(UUID().uuidString).img"
            let destination = DiskStore.downloadsDirectory.appendingPathComponent(fileName)
            try data.write(to: destination, options: .atomic)
            return fileName
        } catch {
            return nil
        }
    }

    static func url(for fileName: String) -> URL {
        DiskStore.downloadsDirectory.appendingPathComponent(fileName)
    }
}
