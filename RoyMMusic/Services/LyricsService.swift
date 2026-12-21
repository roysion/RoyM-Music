import Foundation
import Combine

/// Loads and caches lyrics for the currently playing track.
@MainActor
final class LyricsService: ObservableObject {
    private let registry: SourceRegistry
    private let settings: SettingsStore
    private let demo: DemoLibrary
    private let externalLyrics: LRCLIBLyricsProvider
    private var cache: [String: ParsedLyrics] = [:]
    private var misses: [String: Date] = [:]
    private var cancellables: Set<AnyCancellable> = []
    private let missTTL: TimeInterval = 10 * 60

    init(
        registry: SourceRegistry,
        settings: SettingsStore,
        demo: DemoLibrary = .shared,
        externalLyrics: LRCLIBLyricsProvider? = nil
    ) {
        self.registry = registry
        self.settings = settings
        self.demo = demo
        if let externalLyrics {
            self.externalLyrics = externalLyrics
        } else {
            let version = Bundle.main.object(
                forInfoDictionaryKey: "CFBundleShortVersionString"
            ) as? String ?? "1.0"
            self.externalLyrics = LRCLIBLyricsProvider(
                userAgent: "RoyMMusic/\(version) (https://github.com/roysion/RoyM-Music)"
            )
        }

        settings.$settings
            .map(\.useOnlineLyrics)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.clearCache()
                }
            }
            .store(in: &cancellables)
    }

    func lyrics(for track: Track) async -> ParsedLyrics? {
        let key = track.identityKey
        if let cached = cache[key] { return cached }
        if let missedAt = misses[key],
           Date().timeIntervalSince(missedAt) < missTTL {
            return nil
        }

        let parsed = await loadLyrics(for: track)
        guard !Task.isCancelled else { return nil }

        if let parsed, !parsed.isEmpty {
            cache[key] = parsed
            misses.removeValue(forKey: key)
        } else {
            misses[key] = Date()
        }
        return parsed
    }

    func clearCache() {
        cache = [:]
        misses = [:]
    }

    private func loadLyrics(for track: Track) async -> ParsedLyrics? {
        if track.kind == .demo {
            return demo.lyrics(for: track)
        }

        if track.kind == .remote,
           let sourceLyrics = await registry.fetchLyrics(for: track),
           !sourceLyrics.isEmpty {
            return sourceLyrics
        }

        guard !Task.isCancelled, settings.settings.useOnlineLyrics else {
            return nil
        }
        return await externalLyrics.lyrics(for: track)
    }
}
