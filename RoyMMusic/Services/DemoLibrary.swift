import Foundation

/// The offline demo catalogue bundled with the app. It keeps the app useful before
/// the user adds any online sources and doubles as a reference for the UI.
final class DemoLibrary: @unchecked Sendable {
    static let shared = DemoLibrary()

    private struct Spec {
        let stem: String
        let title: String
        let artist: String
        let album: String
        let coverAsset: String
        let duration: TimeInterval
    }

    private static let specs: [Spec] = [
        Spec(stem: "neon_rain", title: "霓虹雨夜", artist: "RoyM实验室", album: "午夜频率", coverAsset: "CoverNeonRain", duration: 46.29),
        Spec(stem: "ocean_4am", title: "凌晨四点的海", artist: "林间电波", album: "潮汐来信", coverAsset: "CoverOcean4AM", duration: 54.33),
        Spec(stem: "cloud_walk", title: "云端散步", artist: "NOVA", album: "漂浮日记", coverAsset: "CoverCloudWalk", duration: 42.16),
        Spec(stem: "glass_planet", title: "玻璃星球", artist: "RoyM实验室", album: "午夜频率", coverAsset: "CoverGlassPlanet", duration: 48.80),
        Spec(stem: "summer_radio", title: "夏末电台", artist: "林间电波", album: "潮汐来信", coverAsset: "CoverSummerRadio", duration: 45.69),
        Spec(stem: "moonlight", title: "月光失眠", artist: "NOVA", album: "漂浮日记", coverAsset: "CoverMoonlight", duration: 52.82),
        Spec(stem: "city_slowmo", title: "城市慢镜头", artist: "RoyM实验室", album: "午夜频率", coverAsset: "CoverCitySlowmo", duration: 44.77),
        Spec(stem: "backlight", title: "逆光飞行", artist: "林间电波", album: "潮汐来信", coverAsset: "CoverBacklight", duration: 50.81)
    ]

    let tracks: [Track]

    private init() {
        tracks = DemoLibrary.specs.map { spec in
            Track(
                id: "demo::\(spec.stem)",
                title: spec.title,
                artist: spec.artist,
                album: spec.album,
                duration: spec.duration,
                coverURL: nil,
                coverAssetName: spec.coverAsset,
                kind: .demo,
                sourceID: MusicSourceConfig.demoSourceID,
                remoteID: nil,
                resource: "demo_\(spec.stem)",
                qualities: [.high],
                alternates: []
            )
        }
    }

    var featured: Track {
        tracks[0]
    }

    var recommended: [Track] {
        Array(tracks.dropFirst())
    }

    func audioURL(for track: Track) -> URL? {
        guard let resource = track.resource else { return nil }
        return Bundle.main.url(forResource: resource, withExtension: "mp3")
    }

    func lyrics(for track: Track) -> ParsedLyrics? {
        guard let resource = track.resource else { return nil }
        let stem = resource.replacingOccurrences(of: "demo_", with: "lyric_")
        guard let url = Bundle.main.url(forResource: stem, withExtension: "lrc"),
              let content = try? String(contentsOf: url, encoding: .utf8) else {
            return nil
        }
        return LyricParser.parse(lrc: content)
    }

    func search(query: String, limit: Int = 20) -> [Track] {
        let trimmed = query.lxTrimmed
        guard !trimmed.isEmpty else { return [] }
        let foldedQuery = trimmed.lxFolded
        let tokens = trimmed.lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map { String($0).lxFolded }
            .filter { !$0.isEmpty }

        let scored: [Track] = tracks.enumerated().compactMap { index, track -> (Int, Int, Track)? in
            let title = track.title.lxFolded
            let artist = track.artist.lxFolded
            let album = track.album.lxFolded
            let combined = title + artist + album

            var score: Int?
            if title == foldedQuery {
                score = 120
            } else if title.hasPrefix(foldedQuery) {
                score = 100
            } else if title.contains(foldedQuery) {
                score = 85
            } else if artist.contains(foldedQuery) {
                score = 70
            } else if album.contains(foldedQuery) {
                score = 55
            } else if !tokens.isEmpty && tokens.allSatisfy({ combined.contains($0) }) {
                score = 40
            }

            guard let matchScore = score else { return nil }
            return (matchScore, index, track)
        }
        .sorted { (lhs: (Int, Int, Track), rhs: (Int, Int, Track)) -> Bool in
            if lhs.0 == rhs.0 { return lhs.1 < rhs.1 }
            return lhs.0 > rhs.0
        }
        .map { $0.2 }

        return Array(scored.prefix(max(1, limit)))
    }
}
