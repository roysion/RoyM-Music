import Foundation
import Combine

/// Loads and caches lyrics for the currently playing track.
@MainActor
final class LyricsService: ObservableObject {
    private let registry: SourceRegistry
    private let demo: DemoLibrary
    private var cache: [String: ParsedLyrics] = [:]

    init(registry: SourceRegistry, demo: DemoLibrary = .shared) {
        self.registry = registry
        self.demo = demo
    }

    func lyrics(for track: Track) async -> ParsedLyrics? {
        let key = track.identityKey
        if let cached = cache[key] { return cached }

        let parsed: ParsedLyrics?
        switch track.kind {
        case .demo:
            parsed = demo.lyrics(for: track)
        case .remote:
            parsed = await registry.fetchLyrics(for: track)
        case .local, .downloaded:
            parsed = nil
        }

        if let parsed, !parsed.isEmpty {
            cache[key] = parsed
        }
        return parsed
    }

    func clearCache() {
        cache = [:]
    }
}
