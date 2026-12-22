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
    @Published private(set) var dailyThemeTitle: String = "今日精选"

    private let demo = DemoLibrary.shared
    private let refreshInterval: TimeInterval = 15 * 60
    private var lastSignature: String?
    private var lastDayKey: String?
    private var generation = 0

    private struct DailyTheme {
        let title: String
        let hotQuery: String
        let newQuery: String
        let shelfTitle: String
        let shelfSubtitle: String
    }

    private static let dailyThemes: [DailyTheme] = [
        DailyTheme(
            title: "流行热歌",
            hotQuery: "热门",
            newQuery: "新歌",
            shelfTitle: "新歌速递",
            shelfSubtitle: "正在流行的新声音"
        ),
        DailyTheme(
            title: "经典回放",
            hotQuery: "经典",
            newQuery: "老歌",
            shelfTitle: "经典回味",
            shelfSubtitle: "那些熟悉的旋律"
        ),
        DailyTheme(
            title: "民谣时光",
            hotQuery: "民谣",
            newQuery: "新歌",
            shelfTitle: "新歌速递",
            shelfSubtitle: "正在流行的新声音"
        ),
        DailyTheme(
            title: "摇滚现场",
            hotQuery: "摇滚",
            newQuery: "乐队",
            shelfTitle: "乐队现场",
            shelfSubtitle: "鼓点与失真吉他"
        ),
        DailyTheme(
            title: "粤语金曲",
            hotQuery: "粤语",
            newQuery: "经典",
            shelfTitle: "粤语经典",
            shelfSubtitle: "重温港乐黄金年代"
        ),
        DailyTheme(
            title: "治愈轻听",
            hotQuery: "治愈",
            newQuery: "轻音乐",
            shelfTitle: "轻音乐",
            shelfSubtitle: "放松一下耳朵"
        ),
        DailyTheme(
            title: "都市节奏",
            hotQuery: "流行",
            newQuery: "新歌",
            shelfTitle: "通勤新声",
            shelfSubtitle: "路上听点新鲜的"
        )
    ]

    private enum DefaultsKey {
        static let heroDay = "roym.home.heroDay"
        static let heroKey = "roym.home.heroKey"
        static let heroHistory = "roym.home.heroHistory"
    }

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
        let dayKey = currentDayKey()
        if signature == lastSignature,
           dayKey == lastDayKey,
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
        let dayKey = currentDayKey()
        let theme = currentTheme()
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
                dailyThemeTitle = "内置示例"
            } else {
                applyEmpty()
            }
            lastSignature = signature
            lastDayKey = dayKey
            lastUpdated = Date()
            return
        }

        var hotOutcome = await registry.searchAll(
            query: theme.hotQuery,
            limitPerSource: 6,
            includeDemo: false
        )
        guard token == generation, !Task.isCancelled else { return }
        var hotTracks = uniqueRemote(hotOutcome.tracks)
        if hotTracks.isEmpty, theme.hotQuery != "热门" {
            let fallback = await registry.searchAll(
                query: "热门",
                limitPerSource: 6,
                includeDemo: false
            )
            guard token == generation, !Task.isCancelled else { return }
            let fallbackTracks = uniqueRemote(fallback.tracks)
            if !fallbackTracks.isEmpty {
                hotOutcome = fallback
                hotTracks = fallbackTracks
            }
        }

        var newOutcome = await registry.searchAll(
            query: theme.newQuery,
            limitPerSource: 6,
            includeDemo: false
        )
        guard token == generation, !Task.isCancelled else { return }
        var newTracks = uniqueRemote(newOutcome.tracks)
        if newTracks.isEmpty, theme.newQuery != "新歌" {
            let fallback = await registry.searchAll(
                query: "新歌",
                limitPerSource: 6,
                includeDemo: false
            )
            guard token == generation, !Task.isCancelled else { return }
            let fallbackTracks = uniqueRemote(fallback.tracks)
            if !fallbackTracks.isEmpty {
                newOutcome = fallback
                newTracks = fallbackTracks
            }
        }
        let firstFailure = hotOutcome.failures.first?.message ?? newOutcome.failures.first?.message

        guard let hero = selectDailyHero(
            hotTracks: hotTracks,
            newTracks: newTracks,
            dayKey: dayKey
        ) else {
            if registry.isBuiltinSourceEnabled {
                applyDemoFallback(error: firstFailure.map { "线上推荐暂时不可用：\($0)" })
                dailyThemeTitle = "内置示例"
            } else {
                applyEmpty()
                errorMessage = firstFailure ?? "当前音源没有返回推荐内容"
            }
            lastSignature = signature
            lastDayKey = dayKey
            lastUpdated = Date()
            return
        }

        var seen: Set<String> = [hero.identityKey]
        // Keep a deeper hot pool than the four carousel cards need so the home
        // 为你推荐 module has fresh hot picks to rotate into with 换一批.
        let feedTracks = Array(
            hotTracks.filter { track in
                track.identityKey != hero.identityKey && seen.insert(track.identityKey).inserted
            }.prefix(8)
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
                    subtitle: "来自已启用音源 · \(theme.title)",
                    tracks: feedTracks,
                    style: .feed
                )
            )
        }
        if !shelfTracks.isEmpty {
            sections.append(
                HomeFeedSection(
                    id: "home-new",
                    title: theme.shelfTitle,
                    subtitle: theme.shelfSubtitle,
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
        dailyThemeTitle = theme.title
        lastSignature = signature
        lastDayKey = dayKey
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
        lastDayKey = nil
        dailyThemeTitle = "今日精选"
        UserDefaults.standard.removeObject(forKey: DefaultsKey.heroDay)
        UserDefaults.standard.removeObject(forKey: DefaultsKey.heroKey)
        UserDefaults.standard.removeObject(forKey: DefaultsKey.heroHistory)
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

    private func currentDayKey() -> String {
        let components = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return "\(components.year ?? 0)-\(components.month ?? 0)-\(components.day ?? 0)"
    }

    private func currentTheme() -> DailyTheme {
        let day = Calendar.current.ordinality(of: .day, in: .year, for: Date()) ?? 1
        let index = max(0, day - 1) % Self.dailyThemes.count
        return Self.dailyThemes[index]
    }

    private func selectDailyHero(
        hotTracks: [Track],
        newTracks: [Track],
        dayKey: String
    ) -> Track? {
        var ordered: [Track] = []
        var seen: Set<String> = []
        for track in hotTracks + newTracks where seen.insert(track.identityKey).inserted {
            ordered.append(track)
        }
        guard !ordered.isEmpty else { return nil }

        let defaults = UserDefaults.standard
        if defaults.string(forKey: DefaultsKey.heroDay) == dayKey,
           let savedKey = defaults.string(forKey: DefaultsKey.heroKey),
           let saved = ordered.first(where: { $0.identityKey == savedKey }) {
            return saved
        }

        let withCover = ordered.filter { $0.coverImageURL != nil }
        let candidates = withCover + ordered.filter { $0.coverImageURL == nil }
        let history = defaults.stringArray(forKey: DefaultsKey.heroHistory) ?? []
        let selected = candidates.first(where: { !history.contains($0.identityKey) }) ?? candidates[0]

        defaults.set(dayKey, forKey: DefaultsKey.heroDay)
        defaults.set(selected.identityKey, forKey: DefaultsKey.heroKey)
        var updatedHistory = history.filter { $0 != selected.identityKey }
        updatedHistory.append(selected.identityKey)
        if updatedHistory.count > 7 {
            updatedHistory = Array(updatedHistory.suffix(7))
        }
        defaults.set(updatedHistory, forKey: DefaultsKey.heroHistory)
        return selected
    }
}
