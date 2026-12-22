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

/// One automatic home shelf. Categories are searched through the same enabled
/// sources as the daily feed, but their tracks live outside `playbackTracks` so
/// Today's Picks and 为你推荐 keep their daily pool.
private struct HomeCategory {
    let id: String
    let title: String
    let query: String
    let subtitle: String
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
    /// Automatic category shelves. These are intentionally separate from
    /// `sections` so they never leak into `playbackTracks`.
    @Published private(set) var categoryShelves: [HomeFeedSection] = []
    @Published private(set) var isLoadingCategories = false
    /// Base recommendation reasons ("今日热门" / "新发现") keyed by song
    /// identity. HomeView layers personal reasons on top of these.
    @Published private(set) var recommendationReasons: [String: String] = [:]

    private let demo = DemoLibrary.shared
    private let refreshInterval: TimeInterval = 15 * 60
    private var lastSignature: String?
    private var lastDayKey: String?
    private var generation = 0
    private var categoryTask: Task<Void, Never>?
    private let categoryConcurrency = 3
    private let categoryLimitPerSource = 4
    private let categoryShelfLimit = 8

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

    /// The 11 categories requested for automatic shelves. 轻音乐 is handled as
    /// the first category only when the daily shelf is not already titled
    /// 轻音乐, so it is never duplicated.
    private static let categoryShelfDefinitions: [HomeCategory] = [
        HomeCategory(id: "dj", title: "DJ", query: "DJ", subtitle: "节奏律动"),
        HomeCategory(id: "car", title: "车载", query: "车载", subtitle: "路上听的动感旋律"),
        HomeCategory(id: "slowshake", title: "慢摇", query: "慢摇", subtitle: "轻缓律动"),
        HomeCategory(id: "cantonese", title: "粤语", query: "粤语", subtitle: "港乐经典"),
        HomeCategory(id: "guofeng", title: "国风", query: "国风", subtitle: "东方韵味"),
        HomeCategory(id: "western", title: "欧美", query: "欧美", subtitle: "欧美流行"),
        HomeCategory(id: "healing", title: "治愈", query: "治愈", subtitle: "舒缓心情"),
        HomeCategory(id: "nostalgia", title: "怀旧", query: "怀旧", subtitle: "旧时光的旋律"),
        HomeCategory(id: "kids", title: "儿歌", query: "儿歌", subtitle: "童声童趣"),
        HomeCategory(id: "travel", title: "旅行", query: "旅行", subtitle: "出发时的心情"),
        HomeCategory(id: "romantic", title: "浪漫", query: "浪漫", subtitle: "甜蜜时刻")
    ]

    private static let lightMusicCategory = HomeCategory(
        id: "light",
        title: "轻音乐",
        query: "轻音乐",
        subtitle: "放松一下耳朵"
    )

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
        categoryTask?.cancel()
        categoryTask = nil
        categoryShelves = []
        isLoadingCategories = false
        recommendationReasons = [:]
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
        var reasons: [String: String] = [:]
        for track in feedTracks where reasons[track.identityKey] == nil {
            reasons[track.identityKey] = "今日热门"
        }
        for track in shelfTracks {
            reasons[track.identityKey] = "新发现"
        }
        recommendationReasons = reasons
        lastSignature = signature
        lastDayKey = dayKey
        lastUpdated = Date()

        // The hero and daily sections are already published at this point; the
        // category shelves load in the background and fill in progressively.
        scheduleCategoryShelves(
            registry: registry,
            token: token,
            includeLightMusic: !(sections.contains { $0.title == Self.lightMusicCategory.title })
        )
    }

    func reset() {
        generation += 1
        categoryTask?.cancel()
        categoryTask = nil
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
        categoryShelves = []
        isLoadingCategories = false
        recommendationReasons = [:]
        UserDefaults.standard.removeObject(forKey: DefaultsKey.heroDay)
        UserDefaults.standard.removeObject(forKey: DefaultsKey.heroKey)
        UserDefaults.standard.removeObject(forKey: DefaultsKey.heroHistory)
    }

    /// Waits for the current background category fetch. Available for callers
    /// and tests that need deterministic completion; the hero never waits on it.
    func awaitCategoryShelves() async {
        guard let task = categoryTask else { return }
        await task.value
    }

    // MARK: - Category shelves

    private func resolvedCategories(includeLightMusic: Bool) -> [HomeCategory] {
        if !includeLightMusic {
            return Self.categoryShelfDefinitions
        }
        return [Self.lightMusicCategory] + Self.categoryShelfDefinitions
    }

    private func scheduleCategoryShelves(
        registry: SourceRegistry,
        token: Int,
        includeLightMusic: Bool
    ) {
        guard registry.onlineSourceCount > 0 else { return }
        let categories = resolvedCategories(includeLightMusic: includeLightMusic)
        isLoadingCategories = true
        categoryTask = Task { [weak self] in
            guard let self else { return }
            await self.loadCategoryShelves(categories, registry: registry, token: token)
        }
    }

    /// Searches categories in small chunks so the home page can render each
    /// chunk as soon as it arrives. Failures and empty categories are skipped,
    /// and cancellation (new refresh / reset) is observed between chunks.
    private func loadCategoryShelves(
        _ categories: [HomeCategory],
        registry: SourceRegistry,
        token: Int
    ) async {
        defer {
            if token == generation {
                isLoadingCategories = false
                categoryTask = nil
            }
        }
        guard !Task.isCancelled, token == generation else { return }

        var usedKeys: Set<String> = []
        var shelves: [HomeFeedSection] = []
        var offset = 0
        let limitPerSource = categoryLimitPerSource
        while offset < categories.count {
            guard !Task.isCancelled, token == generation else { return }
            let end = min(offset + categoryConcurrency, categories.count)
            let chunk = Array(categories[offset..<end])

            let outcomes = await withTaskGroup(
                of: (Int, [Track]).self,
                returning: [(Int, [Track])].self
            ) { group in
                for (position, category) in chunk.enumerated() {
                    group.addTask { [registry, limitPerSource] in
                        guard !Task.isCancelled else { return (position, []) }
                        let outcome = await registry.searchAll(
                            query: category.query,
                            limitPerSource: limitPerSource,
                            includeDemo: false
                        )
                        return (position, outcome.tracks)
                    }
                }
                var collected: [(Int, [Track])] = []
                for await outcome in group {
                    collected.append(outcome)
                }
                return collected
            }
            guard !Task.isCancelled, token == generation else { return }

            for (position, tracks) in outcomes.sorted(by: { $0.0 < $1.0 }) {
                guard position < chunk.count else { continue }
                let category = chunk[position]
                let picked = uniqueCategoryTracks(tracks, excluding: usedKeys)
                guard !picked.isEmpty else { continue }
                usedKeys.formUnion(picked.map(\.identityKey))
                shelves.append(
                    HomeFeedSection(
                        id: "home-category-\(category.id)",
                        title: category.title,
                        subtitle: "自动推荐 · \(category.subtitle)",
                        tracks: picked,
                        style: .shelf
                    )
                )
            }
            categoryShelves = shelves
            offset = end
        }
        if !Task.isCancelled, token == generation {
            categoryShelves = shelves
        }
    }

    private func uniqueCategoryTracks(_ tracks: [Track], excluding used: Set<String>) -> [Track] {
        var seen = used
        var result: [Track] = []
        for track in tracks where track.kind == .remote {
            guard seen.insert(track.identityKey).inserted else { continue }
            result.append(track)
            if result.count >= categoryShelfLimit { break }
        }
        return result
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
        categoryShelves = []
        isLoadingCategories = false
        var reasons: [String: String] = [:]
        for track in demo.recommended where reasons[track.identityKey] == nil {
            reasons[track.identityKey] = "今日热门"
        }
        recommendationReasons = reasons
    }

    private func applyEmpty() {
        hero = nil
        heroSourceName = nil
        sections = []
        isDemoFallback = false
        errorMessage = nil
        categoryShelves = []
        isLoadingCategories = false
        recommendationReasons = [:]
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
