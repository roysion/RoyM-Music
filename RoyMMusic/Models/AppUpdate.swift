import Foundation

/// A dotted numeric version such as `1.2.0` or `v1.2.0`.
struct AppVersion: Comparable, Equatable, CustomStringConvertible {
    let components: [Int]

    init?(_ raw: String) {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("v") || value.hasPrefix("V") {
            value.removeFirst()
        }
        if let cutoff = value.firstIndex(where: { $0 == "-" || $0 == "+" }) {
            value = String(value[..<cutoff])
        }
        guard !value.isEmpty else { return nil }

        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty,
                  part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let number = Int(String(part)) else {
                return nil
            }
            numbers.append(number)
        }
        while numbers.count < 3 {
            numbers.append(0)
        }
        components = numbers
    }

    var description: String {
        components.map(String.init).joined(separator: ".")
    }

    static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for index in 0..<count {
            let left = index < lhs.components.count ? lhs.components[index] : 0
            let right = index < rhs.components.count ? rhs.components[index] : 0
            if left != right {
                return left < right
            }
        }
        return false
    }

    static func == (lhs: AppVersion, rhs: AppVersion) -> Bool {
        !(lhs < rhs) && !(rhs < lhs)
    }
}

/// The updater's view of the latest GitHub release with a downloadable IPA.
struct AppUpdate: Identifiable, Equatable {
    let id: String
    let version: String
    let tagName: String
    let releasePageURL: URL
    let ipaURL: URL
    let ipaFilename: String
    let ipaSize: Int64

    /// Parses the GitHub "latest release" response and returns an update only
    /// when the release is newer than the running app and has an IPA asset.
    static func parse(releaseJSON: Data, currentVersion: String) -> AppUpdate? {
        guard let current = AppVersion(currentVersion),
              let release = try? JSONDecoder().decode(GitHubRelease.self, from: releaseJSON),
              !release.draft,
              !release.prerelease,
              let latest = AppVersion(release.tagName),
              latest > current,
              let asset = release.ipaAsset,
              asset.browserDownloadURL.scheme == "https",
              release.htmlURL.scheme == "https" else {
            return nil
        }

        return AppUpdate(
            id: release.tagName,
            version: latest.description,
            tagName: release.tagName,
            releasePageURL: release.htmlURL,
            ipaURL: asset.browserDownloadURL,
            ipaFilename: asset.name,
            ipaSize: Int64(asset.size)
        )
    }
}

private struct GitHubRelease: Decodable {
    let tagName: String
    let htmlURL: URL
    let draft: Bool
    let prerelease: Bool
    let assets: [GitHubAsset]

    var ipaAsset: GitHubAsset? {
        let ipas = assets.filter { $0.name.lowercased().hasSuffix(".ipa") }
        return ipas.first(where: { $0.name.lowercased().contains("unsigned") }) ?? ipas.first
    }

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case htmlURL = "html_url"
        case draft
        case prerelease
        case assets
    }
}

private struct GitHubAsset: Decodable {
    let name: String
    let size: Int
    let browserDownloadURL: URL

    enum CodingKeys: String, CodingKey {
        case name
        case size
        case browserDownloadURL = "browser_download_url"
    }
}
