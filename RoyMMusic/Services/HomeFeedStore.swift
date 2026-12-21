import Foundation
import Combine

enum HomeFeedSectionStyle {
    case feed
    case shelf
}

struct HomeFeedSection: Identifiable {
    let id: String
    let title: String
    let subtitle: String?
    let tracks: [Track]
    let style: HomeFeedSectionStyle
}

/// Builds the home discovery feed from the sources the user actually has
/// enabled. The feed uses the same search and resolution pipeline as the
/// Search tab, so imported JSON and LX sources show up automatically.
@MainActor
final class HomeFeedStore: ObservableObject {
    @Published private(set) var hero: Track?
    @Published private(set) var heroSourceName: String?
    @Published private(set) var sections: [HomeFeedSection] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var isDemoFallback = false

    private let demo = DemoLibrary.shared
    private let refreshInterval: TimeInterval = 15 * 60
    private var lastSignature: String?
    private var generation = 0

    var playbackTracks: [Track] {
        var seen: Set<String> = []
        var tracks: [Track] = []
        if let hero, seen.insert(hero.identityKey).inserted {
            tracks.append(hero)
        }
        for section in sections {
            for track in section.tracks where seen.insert(track.identityKey).inserted {
                tracks.append(track)
            }
        }
        return tracks
    }

    func refreshIfNeeded(registry: SourceRegistry) async {
        let signature = registry.homeSourceSignature
        if signature == lastSignature,
           let lastUpdated,
           Date().timeIntervalSince(lastUpdated) < refreshInterval {
            return
        }
        await refresh(registry: registry)
    }

    func refresh(registry: SourceRegistry) async {
        generation += 1
        let token = generation
        let signature = registry.homeSourceSignature
        isLoading = true
        errorMessage = nil
        defer {
            if token == generation {
                isLoading = false
            }
        }

        if registry.onlineSourceCount == 0 {
            guard token == generation, !Task.isCancelled else { return }
            if registry.isBuiltinSourceEnabled {
                applyDemoFallback(error: nil)
            } else {
                applyEmpty()
            }
            lastSignature = signature
            lastUpdated = Date()
            return
        }

        let hotOutcome = await registry.searchAll(
            query: "热门",
            limitPerSource: 6,
            includeDemo: false
        )
        guard token == generation, !Task.isCancelled else { return }

        let newOutcome = await registry.searchAll(
            query: "新歌",
            limitPerSource: 6,
            includeDemo: false
        )
        guard token == generation, !Task.isCancelled else { return }

        let hotTracks = uniqueRemote(hotOutcome.tracks)
        let newTracks = uniqueRemote(newOutcome.tracks)
        let firstFailure = hotOutcome.failures.first?.message ?? newOutcome.failures.first?.message

        guard let first = hotTracks.first(where: { $0.coverImageURL != nil })
            ?? newTracks.first(where: { $0.coverImageURL != nil })
            ?? hotTracks.first
            ?? newTracks.first else {
            if registry.isBuiltinSourceEnabled {
                applyDemoFallback(error: firstFailure.map { "线上推荐暂时不可用：\($0)" })
            } else {
                applyEmpty()
                errorMessage = firstFailure ?? "当前音源没有返回推荐内容"
            }
            lastSignature = signature
            lastUpdated = Date()
            return
        }

        let hero = first
        var seen: Set<String> = [hero.identityKey]
        let feedTracks = Array(
            hotTracks.filter { track in
                track.identityKey != hero.identityKey && seen.insert(track.identityKey).inserted
            }.prefix(4)
        )
        let shelfTracks = Array(
            newTracks.filter { seen.insert($0.identityKey).inserted }.prefix(10)
        )

        var sections: [HomeFeedSection] = []
        if !feedTracks.isEmpty {
            sections.append(
                HomeFeedSection(
                    id: "home-feed",
                    title: "为你推荐",
                    subtitle: "根据已启用音源发现的歌曲",
                    tracks: feedTracks,
                    style: .feed
                )
            )
        }
        if !shelfTracks.isEmpty {
            sections.append(
                HomeFeedSection(
                    id: "home-new",
                    title: "新歌速递",
                    subtitle: "正在流行的新声音",
                    tracks: shelfTracks,
                    style: .shelf
                )
            )
        }

        self.hero = hero
        heroSourceName = registry.displayName(for: hero.sourceID)
        self.sections = sections
        isDemoFallback = false
        errorMessage = nil
        lastSignature = signature
        lastUpdated = Date()
    }

    func reset() {
        generation += 1
        hero = nil
        heroSourceName = nil
        sections = []
        isLoading = false
        errorMessage = nil
        lastUpdated = nil
        isDemoFallback = false
        lastSignature = nil
    }

    private func applyDemoFallback(error: String?) {
        hero = demo.featured
        heroSourceName = SourceRegistry.builtinSourceName
        sections = [
            HomeFeedSection(
                id: "home-demo",
                title: "为你推荐",
                subtitle: "来自内置示例音源",
                tracks: demo.recommended,
                style: .shelf
            )
        ]
        isDemoFallback = true
        errorMessage = error
    }

    private func applyEmpty() {
        hero = nil
        heroSourceName = nil
        sections = []
        isDemoFallback = false
        errorMessage = nil
    }

    private func uniqueRemote(_ tracks: [Track]) -> [Track] {
        var seen: Set<String> = []
        return tracks.filter { track in
            track.kind == .remote && seen.insert(track.identityKey).inserted
        }
    }
}
