import Foundation
import Combine

@MainActor
final class UpdateManager: ObservableObject {
    @Published private(set) var prompt: AppUpdate?
    @Published private(set) var isDownloading = false
    @Published private(set) var downloadError: String?

    private let currentVersionString: String
    private let defaults: UserDefaults
    private let apiSession: URLSession
    private let downloadSession: URLSession
    private var lastCheckAt: Date?
    private var isChecking = false

    private enum Keys {
        static let ignoredVersion = "roym.update.ignoredVersion"
        static let snoozedVersion = "roym.update.snoozedVersion"
        static let snoozedUntil = "roym.update.snoozedUntil"
    }

    private enum Constants {
        static let releaseEndpoint = URL(
            string: "https://api.github.com/repos/roysion/RoyM-Music/releases/latest"
        )!
        static let minimumCheckInterval: TimeInterval = 15 * 60
        static let snoozeInterval: TimeInterval = 24 * 60 * 60
    }

    init(
        bundle: Bundle = .main,
        defaults: UserDefaults = .standard,
        apiSession: URLSession? = nil,
        downloadSession: URLSession? = nil
    ) {
        currentVersionString =
            bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "0.0.0"
        self.defaults = defaults

        if let apiSession {
            self.apiSession = apiSession
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 20
            configuration.timeoutIntervalForResource = 40
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.apiSession = URLSession(configuration: configuration)
        }

        if let downloadSession {
            self.downloadSession = downloadSession
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 60
            configuration.timeoutIntervalForResource = 600
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.downloadSession = URLSession(configuration: configuration)
        }
    }

    /// Checks the latest public GitHub release. Automatic checks are throttled;
    /// launch checks pass `force: true` to bypass the in-memory throttle.
    func checkForUpdate(force: Bool = false) async {
        guard !isChecking, !isDownloading else { return }
        if !force, let lastCheckAt,
           Date().timeIntervalSince(lastCheckAt) < Constants.minimumCheckInterval {
            return
        }

        isChecking = true
        lastCheckAt = Date()
        defer { isChecking = false }

        do {
            let data = try await fetchLatestRelease()
            guard let update = AppUpdate.parse(
                releaseJSON: data,
                currentVersion: currentVersionString
            ) else {
                prompt = nil
                return
            }

            guard !isIgnored(update), !isSnoozed(update) else {
                prompt = nil
                return
            }

            if prompt?.id != update.id {
                downloadError = nil
            }
            prompt = update
        } catch {
            // Automatic checks stay silent; the next launch/foreground retries.
        }
    }

    func dismissPrompt() {
        guard let current = prompt else { return }
        defaults.set(current.version, forKey: Keys.snoozedVersion)
        defaults.set(
            Date().addingTimeInterval(Constants.snoozeInterval).timeIntervalSince1970,
            forKey: Keys.snoozedUntil
        )
        prompt = nil
        downloadError = nil
    }

    func ignoreCurrentVersion() {
        guard let current = prompt else { return }
        defaults.set(current.version, forKey: Keys.ignoredVersion)
        prompt = nil
        downloadError = nil
    }

    /// Downloads the latest IPA and immediately presents the system share sheet.
    func downloadAndShareLatestIPA() async {
        guard let update = prompt, !isDownloading else { return }
        isDownloading = true
        downloadError = nil
        defer { isDownloading = false }

        do {
            let (temporaryURL, response) = try await downloadIPA(for: update)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else {
                throw UpdateManagerError.invalidResponse
            }
            try validateIPA(at: temporaryURL)
            let destination = try prepareDestination(for: update)
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: temporaryURL, to: destination)

            do {
                try SharePresenter.present(fileURL: destination)
            } catch {
                downloadError = error.localizedDescription
            }
        } catch {
            downloadError = "下载失败：\(error.localizedDescription)"
        }
    }

    private func fetchLatestRelease() async throws -> Data {
        var request = URLRequest(url: Constants.releaseEndpoint)
        request.httpMethod = "GET"
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue(
            "RoyMMusic-iOS/\(currentVersionString)",
            forHTTPHeaderField: "User-Agent"
        )
        request.cachePolicy = .reloadIgnoringLocalCacheData

        let (data, response) = try await apiSession.data(for: request)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            throw UpdateManagerError.invalidResponse
        }
        return data
    }

    private func downloadIPA(for update: AppUpdate) async throws -> (URL, URLResponse) {
        var request = URLRequest(url: update.ipaURL)
        request.httpMethod = "GET"
        request.setValue(
            "RoyMMusic-iOS/\(currentVersionString)",
            forHTTPHeaderField: "User-Agent"
        )
        request.cachePolicy = .reloadIgnoringLocalCacheData
        return try await downloadSession.download(for: request)
    }

    private func validateIPA(at url: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let header = try handle.read(upToCount: 2) ?? Data()
        guard header == Data([UInt8(0x50), UInt8(0x4B)]) else {
            throw UpdateManagerError.invalidIPA
        }
    }

    private func prepareDestination(for update: AppUpdate) throws -> URL {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("RoyMUpdates", isDirectory: true)
        if fileManager.fileExists(atPath: directory.path) {
            try? fileManager.removeItem(at: directory)
        }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

        let extractedName = URL(fileURLWithPath: update.ipaFilename).lastPathComponent
        let filename = extractedName.isEmpty
            ? "RoyM-Music-\(update.version)-unsigned.ipa"
            : extractedName
        return directory.appendingPathComponent(filename, isDirectory: false)
    }

    private func isIgnored(_ update: AppUpdate) -> Bool {
        defaults.string(forKey: Keys.ignoredVersion) == update.version
    }

    private func isSnoozed(_ update: AppUpdate) -> Bool {
        guard defaults.string(forKey: Keys.snoozedVersion) == update.version else {
            return false
        }
        let until = defaults.double(forKey: Keys.snoozedUntil)
        return until > Date().timeIntervalSince1970
    }
}

private enum UpdateManagerError: LocalizedError {
    case invalidResponse
    case invalidIPA

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "服务器返回了无效响应"
        case .invalidIPA:
            return "下载的文件不是有效的 IPA，请稍后重试"
        }
    }
}
