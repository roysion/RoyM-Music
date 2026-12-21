import Foundation

/// Small JSON-file persistence layer. The app's data set is intentionally tiny,
/// so synchronous atomic writes keep the model simple and predictable.
enum DiskStore {
    static let folderName = "RoyMMusic"

    static var appSupportDirectory: URL {
        ensureDirectory(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(folderName, isDirectory: true))
    }

    static var documentsDirectory: URL {
        ensureDirectory(FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(folderName, isDirectory: true))
    }

    static var downloadsDirectory: URL {
        ensureDirectory(documentsDirectory.appendingPathComponent("Downloads", isDirectory: true))
    }

    static var localMusicDirectory: URL {
        ensureDirectory(documentsDirectory.appendingPathComponent("LocalMusic", isDirectory: true))
    }

    @discardableResult
    private static func ensureDirectory(_ url: URL) -> URL {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func fileURL(_ fileName: String) -> URL {
        appSupportDirectory.appendingPathComponent(fileName, isDirectory: false)
    }

    static func load<T: Decodable>(_ type: T.Type, from fileName: String) -> T? {
        let url = fileURL(fileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(type, from: data)
        } catch {
            #if DEBUG
            print("[DiskStore] Failed to decode \(fileName): \(error)")
            #endif
            return nil
        }
    }

    static func save<T: Encodable>(_ value: T, to fileName: String) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            let data = try encoder.encode(value)
            try data.write(to: fileURL(fileName), options: .atomic)
        } catch {
            #if DEBUG
            print("[DiskStore] Failed to save \(fileName): \(error)")
            #endif
        }
    }

    static func remove(_ fileName: String) {
        try? FileManager.default.removeItem(at: fileURL(fileName))
    }

    static func removeFile(at url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}
