import Foundation
import Combine
import os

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
    /// Set only for automatically generated category shelves. HomeView uses it
    /// to load the full (~100 track) category queue on demand.
    let categoryID: String?

    init(
        id: String,
        title: String,
        subtitle: String? = nil,
        tracks: [Track],
        style: HomeFeedSectionStyle,
        categoryID: String? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.tracks = tracks
        self.style = style
        self.categoryID = categoryID
    }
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

/// Everything Home observes. Keeping it in one value lets a load publish one
/// coherent transition to SwiftUI instead of a burst of `@Published` writes.
private struct HomeFeedState {
    var hero: Track?
    var heroSourceName: String?
    var sections: [HomeFeedSection] = []
    /// Derived from `hero` + `sections`; updated with every state transition so
    /// Home's several reads per body never redo the dedupe.
    var playbackTracks: [Track] = []
    var isLoading = false
    var errorMessage: String?
    var lastUpdated: Date?
    var isDemoFallback = false
    var dailyThemeTitle: String = String(localized: "今日精选")
    var categoryShelves: [HomeFeedSection] = []
    var isLoadingCategories = false
    /// Base recommendation reasons ("今日热门" / "新发现") keyed by song
    /// identity. HomeView layers personal reasons on top of these.
    var recommendationReasons: [String: String] = [:]
    /// Category IDs whose full (~100 song) queue is currently being assembled.
    /// HomeView disables their cards and shows a subtle progress indicator.
    var preparingCategoryQueueIDs: Set<String> = []
    /// Chart-driven hot shelf. It is filled from a persisted `HomeChartSnapshot`
    /// (TTL 30 minutes) and refreshed in the background; the hero and daily
    /// sections never wait on chart loading.
    var chartShelf: HomeFeedSection?
    /// Song identity -> chart rank for the current hot chart. HomeView uses it
    /// to rank For You and to explain chart-backed recommendations.
    var chartRankByKey: [String: Int] = [:]
}

/// Builds the home discovery feed from the sources the user actually has
/// enabled. The feed uses the same search and resolution pipeline as the
/// Search tab, so imported JSON and LX sources show up automatically.
@MainActor
final class HomeFeedStore: ObservableObject {
    @Published private var state = HomeFeedState()

    var hero: Track? { state.hero }
    var heroSourceName: String? { state.heroSourceName }
    var sections: [HomeFeedSection] { state.sections }
    var isLoading: Bool { state.isLoading }
    var errorMessage: String? { state.errorMessage }
    var lastUpdated: Date? { state.lastUpdated }
    var isDemoFallback: Bool { state.isDemoFallback }
    var dailyThemeTitle: String { state.dailyThemeTitle }
    /// Automatic category shelves. These are intentionally separate from
    /// `sections` so they never leak into `playbackTracks`.
    var categoryShelves: [HomeFeedSection] { state.categoryShelves }
    var isLoadingCategories: Bool { state.isLoadingCategories }
    var recommendationReasons: [String: String] { state.recommendationReasons }
    var preparingCategoryQueueIDs: Set<String> { state.preparingCategoryQueueIDs }
    var chartShelf: HomeFeedSection? { state.chartShelf }
    var chartRankByKey: [String: Int] { state.chartRankByKey }

    private func updateState(_ mutate: (inout HomeFeedState) -> Void) {
        var next = state
        mutate(&next)
        next.playbackTracks = Self.makePlaybackTracks(
            hero: next.hero,
            sections: next.sections
        )
        state = next
    }

    private static func makePlaybackTracks(
        hero: Track?,
        sections: [HomeFeedSection]
    ) -> [Track] {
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

    private let demo = DemoLibrary.shared
    private let performanceSignposter = OSSignposter(
        subsystem: "com.roym.music",
        category: "Home"
    )
    private let refreshInterval: TimeInterval = 15 * 60
    private var lastSignature: String?
    private var lastDayKey: String?
    private var generation = 0
    private var categoryTask: Task<Void, Never>?
    private let categoryConcurrency = 3
    private let categoryLimitPerSource = 12
    private let categoryShelfLimit = 10
    private let categoryQueueTarget = 100
    private let categoryQueueLimitPerSource = 20
    private let categoryCacheLifetime: TimeInterval = 6 * 60 * 60
    private let categoryQueueCacheLifetime: TimeInterval = 6 * 60 * 60
    private let chartSnapshotLifetime: TimeInterval = 30 * 60
    private let chartShelfLimit = 10
    /// Localized shelf titles are stored in this cache, so keep one file per
    /// language. Switching the app language then cannot surface stale titles.
    private static var categoryShelfCacheFile: String {
        let identifier = Locale.current.identifier.replacingOccurrences(of: "/", with: "_")
        return "home-category-shelves-v1-\(identifier).json"
    }

    /// One cached automatic shelf. Kept separate from `HomeFeedSection` so the
    /// on-disk shape does not depend on UI-only enums.
    private struct CachedCategoryShelf: Codable, Sendable {
        let id: String
        let title: String
        let subtitle: String?
        let categoryID: String?
        let tracks: [Track]
    }

    private struct CachedCategoryShelves: Codable, Sendable {
        let signature: String
        let dayKey: String
        let includeLightMusic: Bool
        let storedAt: Date
        let shelves: [CachedCategoryShelf]
    }

    private struct CategoryQueueCacheEntry {
        let signature: String
        let dayKey: String
        let storedAt: Date
        let tracks: [Track]
    }

    private var cachedShelves: CachedCategoryShelves?
    private var didLoadShelfDiskCache = false
    private var categoryQueueCache: [String: CategoryQueueCacheEntry] = [:]
    private var categoryQueueTasks: [String: Task<[Track]?, Never>] = [:]
    private var categoryQueueTaskIDs: [String: UUID] = [:]
    private var chartTask: Task<Void, Never>?
    /// Identifies an automatic refresh already in flight so the home screen's
    /// multiple refresh triggers (tab return, day change, task identity) do
    /// not cancel and restart the same category / chart work.
    private var isRefreshing = false
    private var activeRefreshSignature: String?
    private var activeRefreshDayKey: String?

    private struct DailyTheme {
        let title: String
        let hotQuery: String
        let newQuery: String
        let shelfTitle: String
        let shelfSubtitle: String
    }

    private static let dailyThemes: [DailyTheme] = [
        DailyTheme(
            title: String(localized: "流行热歌"),
            hotQuery: "热门",
            newQuery: "新歌",
            shelfTitle: String(localized: "新歌速递"),
            shelfSubtitle: String(localized: "正在流行的新声音")
        ),
        DailyTheme(
            title: String(localized: "经典回放"),
            hotQuery: "经典",
            newQuery: "老歌",
            shelfTitle: String(localized: "经典回味"),
            shelfSubtitle: String(localized: "那些熟悉的旋律")
        ),
        DailyTheme(
            title: String(localized: "民谣时光"),
            hotQuery: "民谣",
            newQuery: "新歌",
            shelfTitle: String(localized: "新歌速递"),
            shelfSubtitle: String(localized: "正在流行的新声音")
        ),
        DailyTheme(
            title: String(localized: "摇滚现场"),
            hotQuery: "摇滚",
            newQuery: "乐队",
            shelfTitle: String(localized: "乐队现场"),
            shelfSubtitle: String(localized: "鼓点与失真吉他")
        ),
        DailyTheme(
            title: String(localized: "粤语金曲"),
            hotQuery: "粤语",
            newQuery: "经典",
            shelfTitle: String(localized: "粤语经典"),
            shelfSubtitle: String(localized: "重温港乐黄金年代")
        ),
        DailyTheme(
            title: String(localized: "治愈轻听"),
            hotQuery: "治愈",
            newQuery: "轻音乐",
            shelfTitle: String(localized: "轻音乐"),
            shelfSubtitle: String(localized: "放松一下耳朵")
        ),
        DailyTheme(
            title: String(localized: "都市节奏"),
            hotQuery: "流行",
            newQuery: "新歌",
            shelfTitle: String(localized: "通勤新声"),
            shelfSubtitle: String(localized: "路上听点新鲜的")
        )
    ]

    /// The 11 categories requested for automatic shelves. 轻音乐 is handled as
    /// the first category only when the daily shelf is not already titled
    /// 轻音乐, so it is never duplicated.
    private static let categoryShelfDefinitions: [HomeCategory] = [
        HomeCategory(id: "dj", title: "DJ", query: "DJ", subtitle: String(localized: "节奏律动")),
        HomeCategory(id: "car", title: String(localized: "车载"), query: "车载", subtitle: String(localized: "路上听的动感旋律")),
        HomeCategory(id: "slowshake", title: String(localized: "慢摇"), query: "慢摇", subtitle: String(localized: "轻缓律动")),
        HomeCategory(id: "cantonese", title: String(localized: "粤语"), query: "粤语", subtitle: String(localized: "港乐经典")),
        HomeCategory(id: "guofeng", title: String(localized: "国风"), query: "国风", subtitle: String(localized: "东方韵味")),
        HomeCategory(id: "western", title: String(localized: "欧美"), query: "欧美", subtitle: String(localized: "欧美流行")),
        HomeCategory(id: "healing", title: String(localized: "治愈"), query: "治愈", subtitle: String(localized: "舒缓心情")),
        HomeCategory(id: "nostalgia", title: String(localized: "怀旧"), query: "怀旧", subtitle: String(localized: "旧时光的旋律")),
        HomeCategory(id: "kids", title: String(localized: "儿歌"), query: "儿歌", subtitle: String(localized: "童声童趣")),
        HomeCategory(id: "travel", title: String(localized: "旅行"), query: "旅行", subtitle: String(localized: "出发时的心情")),
        HomeCategory(id: "romantic", title: String(localized: "浪漫"), query: "浪漫", subtitle: String(localized: "甜蜜时刻"))
    ]

    private static let lightMusicCategory = HomeCategory(
        id: "light",
        title: String(localized: "轻音乐"),
        query: "轻音乐",
        subtitle: String(localized: "放松一下耳朵")
    )

    private static let categoriesByID: [String: HomeCategory] = {
        let all = [lightMusicCategory] + categoryShelfDefinitions
        return Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    }()

    /// Related queries used only when the primary category search cannot fill
    /// the on-demand full queue. The first entry is the category query itself.
    private static func categoryQueueQueries(for query: String) -> [String] {
        let trimmed = query.lxTrimmed
        guard !trimmed.isEmpty else { return [] }
        let candidates = [
            trimmed,
            "\(trimmed) 音乐",
            "\(trimmed) 歌曲",
            "热门 \(trimmed)",
            "\(trimmed) 经典",
            "\(trimmed) 精选",
            "\(trimmed) 合集"
        ]
        var seen = Set<String>()
        return candidates.filter { seen.insert($0.lxFolded).inserted }
    }

    /// Only used to top up an automatic shelf that came back short.
    private static func categoryShelfFallbackQueries(for query: String) -> [String] {
        let trimmed = query.lxTrimmed
        guard !trimmed.isEmpty else { return [] }
        return ["\(trimmed) 音乐", "\(trimmed) 歌曲"]
    }

    private enum DefaultsKey {
        static let heroDay = "roym.home.heroDay"
        static let heroKey = "roym.home.heroKey"
        static let heroHistory = "roym.home.heroHistory"
    }

    var playbackTracks: [Track] { state.playbackTracks }

    func refreshIfNeeded(registry: SourceRegistry) async {
        let signature = registry.homeSourceSignature
        let dayKey = currentDayKey()
        // A refresh for this exact source set / day is already running: the
        // work would cancel and restart itself, so let the active one finish.
        if isRefreshing,
           activeRefreshSignature == signature,
           activeRefreshDayKey == dayKey {
            return
        }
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
        categoryTask?.cancel()
        categoryTask = nil
        chartTask?.cancel()
        chartTask = nil
        cancelCategoryQueueTasks()
        isRefreshing = true
        activeRefreshSignature = signature
        activeRefreshDayKey = dayKey

        // One coherent transition into the loading state instead of resetting
        // each published field separately.
        updateState { state in
            state.isLoading = true
            state.errorMessage = nil
            state.isLoadingCategories = false
            state.recommendationReasons = [:]
            state.preparingCategoryQueueIDs.removeAll()
            if signature != lastSignature {
                // A different source set invalidates the previous automatic
                // shelves. A same-source refresh keeps them visible while the
                // cache is checked, so the home page never flashes empty.
                state.categoryShelves = []
                state.chartShelf = nil
                state.chartRankByKey = [:]
            }
        }
        defer {
            if token == generation {
                if state.isLoading {
                    updateState { $0.isLoading = false }
                }
                isRefreshing = false
                activeRefreshSignature = nil
                activeRefreshDayKey = nil
            }
        }

        if registry.onlineSourceCount == 0 {
            guard token == generation, !Task.isCancelled else { return }
            if registry.isBuiltinSourceEnabled {
                applyDemoFallback(error: nil, updatedAt: Date())
            } else {
                applyEmpty(error: nil, updatedAt: Date())
            }
            lastSignature = signature
            lastDayKey = dayKey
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
                applyDemoFallback(
                    error: firstFailure.map { String(localized: "线上推荐暂时不可用：\($0)") },
                    updatedAt: Date()
                )
            } else {
                applyEmpty(
                    error: firstFailure ?? String(localized: "当前音源没有返回推荐内容"),
                    updatedAt: Date()
                )
            }
            lastSignature = signature
            lastDayKey = dayKey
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
                    title: String(localized: "为你推荐"),
                    subtitle: String(localized: "来自已启用音源 · \(theme.title)"),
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

        var reasons: [String: String] = [:]
        for track in feedTracks where reasons[track.identityKey] == nil {
            reasons[track.identityKey] = "今日热门"
        }
        for track in shelfTracks {
            reasons[track.identityKey] = "新发现"
        }

        let includeLightMusic = !(sections.contains { $0.title == Self.lightMusicCategory.title })
        let cachedShelves = cachedCategoryShelves(
            signature: signature,
            dayKey: dayKey,
            includeLightMusic: includeLightMusic
        )

        // Publish the whole daily result plus the cached category shelves in
        // one transition. A miss only flips the category loading flag here;
        // the shelf task fills its own chunks in later.
        updateState { state in
            state.hero = hero
            state.heroSourceName = registry.displayName(for: hero.sourceID)
            state.sections = sections
            state.isDemoFallback = false
            state.errorMessage = nil
            state.dailyThemeTitle = theme.title
            state.recommendationReasons = reasons
            state.lastUpdated = Date()
            state.isLoading = false
            if let cachedShelves {
                // Reuse the short-lived shelf cache instead of re-searching all
                // eleven categories on every refresh.
                state.categoryShelves = cachedShelves
                state.isLoadingCategories = false
            } else {
                state.isLoadingCategories = true
            }
        }
        lastSignature = signature
        lastDayKey = dayKey

        if cachedShelves == nil {
            let excludedKeys = Set(
                [hero.identityKey] + sections.flatMap { $0.tracks.map(\.identityKey) }
            )
            scheduleCategoryShelves(
                registry: registry,
                token: token,
                includeLightMusic: includeLightMusic,
                excludedKeys: excludedKeys,
                signature: signature,
                dayKey: dayKey
            )
        }

        // Chart data is deliberately scheduled after the daily content and
        // category shelves are published. It only reads the shared ChartStore
        // cache or refreshes it in the background; failures keep the last good
        // shelf (or hide it) without affecting the rest of the feed.
        scheduleChartSnapshot(
            registry: registry,
            token: token,
            signature: signature,
            dayKey: dayKey
        )
    }

    func reset() {
        generation += 1
        categoryTask?.cancel()
        categoryTask = nil
        chartTask?.cancel()
        chartTask = nil
        cancelCategoryQueueTasks()
        state = HomeFeedState()
        isRefreshing = false
        activeRefreshSignature = nil
        activeRefreshDayKey = nil
        lastSignature = nil
        lastDayKey = nil
        cachedShelves = nil
        didLoadShelfDiskCache = true
        categoryQueueCache.removeAll()
        DiskStore.remove(Self.categoryShelfCacheFile)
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
        includeLightMusic: Bool,
        excludedKeys: Set<String>,
        signature: String,
        dayKey: String
    ) {
        guard registry.onlineSourceCount > 0 else { return }
        let categories = resolvedCategories(includeLightMusic: includeLightMusic)
        // The caller has already published `isLoadingCategories = true` in the
        // same transition as the daily shelves.
        categoryTask = Task { [weak self] in
            guard let self else { return }
            await self.loadCategoryShelves(
                categories,
                registry: registry,
                token: token,
                excludedKeys: excludedKeys,
                includeLightMusic: includeLightMusic,
                signature: signature,
                dayKey: dayKey
            )
        }
    }

    /// Searches categories in small chunks so the home page can render each
    /// chunk as soon as it arrives. Failures and empty categories are skipped,
    /// and cancellation (new refresh / reset) is observed between chunks.
    private func loadCategoryShelves(
        _ categories: [HomeCategory],
        registry: SourceRegistry,
        token: Int,
        excludedKeys: Set<String>,
        includeLightMusic: Bool,
        signature: String,
        dayKey: String
    ) async {
        defer {
            if token == generation {
                if state.isLoadingCategories {
                    updateState { $0.isLoadingCategories = false }
                }
                categoryTask = nil
            }
        }
        guard !Task.isCancelled, token == generation else { return }
        let interval = performanceSignposter.beginInterval("Category shelf load")
        defer { performanceSignposter.endInterval("Category shelf load", interval) }

        // Exclude the currently visible daily hero / For You / new songs so an
        // automatic shelf does not repeat the main sections. Duplicate tracks
        // between category shelves are removed as well.
        var usedKeys = excludedKeys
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
                var picked = uniqueCategoryTracks(tracks, excluding: usedKeys)
                if picked.count < categoryShelfLimit {
                    // Sources may return fewer than ten unique songs (or the
                    // daily sections consumed some). Top up on demand with one
                    // or two related queries instead of searching them always.
                    for query in Self.categoryShelfFallbackQueries(for: category.query) {
                        guard !Task.isCancelled, token == generation else { return }
                        let outcome = await registry.searchAll(
                            query: query,
                            limitPerSource: limitPerSource,
                            includeDemo: false
                        )
                        guard !Task.isCancelled, token == generation else { return }
                        mergeUniqueCategoryTracks(
                            &picked,
                            from: outcome.tracks,
                            excluding: usedKeys
                        )
                        if picked.count >= categoryShelfLimit { break }
                    }
                }
                guard !picked.isEmpty else { continue }
                usedKeys.formUnion(picked.map(\.identityKey))
                shelves.append(
                    HomeFeedSection(
                        id: "home-category-\(category.id)",
                        title: category.title,
                        subtitle: String(localized: "自动推荐 · \(category.subtitle)"),
                        tracks: picked,
                        style: .shelf,
                        categoryID: category.id
                    )
                )
            }
            let isLastChunk = end >= categories.count
            let shelvesChanged = shelves.count != state.categoryShelves.count
            if shelvesChanged || isLastChunk {
                // Progressive fill: publish at most one transition per chunk,
                // and combine the final chunk with clearing the loading flag.
                updateState { state in
                    if shelvesChanged || isLastChunk {
                        state.categoryShelves = shelves
                    }
                    if isLastChunk {
                        state.isLoadingCategories = false
                    }
                }
            }
            offset = end
        }
        if !Task.isCancelled, token == generation {
            storeCategoryShelves(
                shelves,
                signature: signature,
                dayKey: dayKey,
                includeLightMusic: includeLightMusic
            )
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

    private func mergeUniqueCategoryTracks(
        _ picked: inout [Track],
        from tracks: [Track],
        excluding used: Set<String>
    ) {
        var seen = used
        seen.formUnion(picked.map(\.identityKey))
        for track in tracks where track.kind == .remote {
            guard picked.count < categoryShelfLimit else { break }
            if seen.insert(track.identityKey).inserted {
                picked.append(track)
            }
        }
    }

    // MARK: - Category caches

    private func cachedCategoryShelves(
        signature: String,
        dayKey: String,
        includeLightMusic: Bool
    ) -> [HomeFeedSection]? {
        loadCategoryShelfDiskCacheIfNeeded()
        guard let cache = cachedShelves,
              cache.signature == signature,
              cache.dayKey == dayKey,
              cache.includeLightMusic == includeLightMusic,
              Date().timeIntervalSince(cache.storedAt) < categoryCacheLifetime,
              !cache.shelves.isEmpty else {
            return nil
        }
        performanceSignposter.emitEvent("Category shelf cache hit")
        return cache.shelves.map { shelf in
            HomeFeedSection(
                id: shelf.id,
                title: shelf.title,
                subtitle: shelf.subtitle,
                tracks: shelf.tracks,
                style: .shelf,
                categoryID: shelf.categoryID
            )
        }
    }

    private func loadCategoryShelfDiskCacheIfNeeded() {
        guard !didLoadShelfDiskCache else { return }
        didLoadShelfDiskCache = true
        cachedShelves = DiskStore.load(
            CachedCategoryShelves.self,
            from: Self.categoryShelfCacheFile
        )
    }

    private func storeCategoryShelves(
        _ shelves: [HomeFeedSection],
        signature: String,
        dayKey: String,
        includeLightMusic: Bool
    ) {
        let record = CachedCategoryShelves(
            signature: signature,
            dayKey: dayKey,
            includeLightMusic: includeLightMusic,
            storedAt: Date(),
            shelves: shelves.map { shelf in
                CachedCategoryShelf(
                    id: shelf.id,
                    title: shelf.title,
                    subtitle: shelf.subtitle,
                    categoryID: shelf.categoryID,
                    tracks: shelf.tracks
                )
            }
        )
        cachedShelves = record
        let fileName = Self.categoryShelfCacheFile
        Task.detached(priority: .utility) {
            DiskStore.save(record, to: fileName)
        }
    }

    // MARK: - On-demand full category queue

    func isPreparingCategoryQueue(_ categoryID: String) -> Bool {
        state.preparingCategoryQueueIDs.contains(categoryID)
    }

    /// Builds (or returns a cached) full category queue of up to 100 unique
    /// tracks from the enabled sources. The visible shelf tracks (including the
    /// tapped one) are always kept at the front in their displayed order, so the
    /// tapped track keeps its position in the player queue.
    ///
    /// Loads happen only when a category card is tapped; the initial home feed
    /// never prefetches every category's full queue. Repeated taps while a load
    /// is in flight are ignored (HomeView also disables the cards).
    func prepareFullCategoryQueue(
        for categoryID: String,
        seedTracks: [Track],
        registry: SourceRegistry
    ) async -> [Track]? {
        await loadFullCategoryQueue(
            categoryID: categoryID,
            seedTracks: seedTracks,
            registry: registry,
            joinsInFlight: false
        )
    }

    /// Full queue access for the dedicated category page. Unlike the card-tap
    /// path this joins an already running request instead of returning nil, so
    /// opening "查看全部" while the same queue is loading does not start another
    /// 100-track fetch. A completed queue is returned from the memory cache.
    func fullCategoryQueue(
        for categoryID: String,
        seedTracks: [Track],
        registry: SourceRegistry
    ) async -> [Track]? {
        await loadFullCategoryQueue(
            categoryID: categoryID,
            seedTracks: seedTracks,
            registry: registry,
            joinsInFlight: true
        )
    }

    private func loadFullCategoryQueue(
        categoryID: String,
        seedTracks: [Track],
        registry: SourceRegistry,
        joinsInFlight: Bool
    ) async -> [Track]? {
        guard let category = Self.categoriesByID[categoryID] else { return nil }
        let signature = registry.homeSourceSignature
        let dayKey = currentDayKey()

        if let cached = cachedCategoryQueue(
            categoryID: categoryID,
            signature: signature,
            dayKey: dayKey
        ) {
            performanceSignposter.emitEvent("Category queue cache hit")
            return composeCategoryQueue(base: cached, seedTracks: seedTracks)
        }

        if let task = categoryQueueTasks[categoryID] {
            // The tap path keeps its old behavior: a second tap during a load
            // is ignored. The detail page joins the running request instead.
            guard joinsInFlight else { return nil }
            performanceSignposter.emitEvent("Category queue joined in-flight")
            let base = await task.value
            guard !task.isCancelled, !Task.isCancelled else { return nil }
            return composeCategoryQueue(base: base ?? [], seedTracks: seedTracks)
        }

        let taskID = UUID()
        let token = generation
        updateState { $0.preparingCategoryQueueIDs.insert(categoryID) }
        let task = Task<[Track]?, Never> { [weak self] in
            guard let self else { return nil }
            let base = await self.buildFullCategoryQueue(
                category: category,
                registry: registry,
                token: token,
                seedTracks: seedTracks
            )
            guard !Task.isCancelled else { return nil }
            let signatureStillValid = registry.homeSourceSignature == signature
            if token == self.generation,
               signatureStillValid,
               dayKey == self.currentDayKey(),
               !base.isEmpty {
                self.categoryQueueCache[categoryID] = CategoryQueueCacheEntry(
                    signature: signature,
                    dayKey: dayKey,
                    storedAt: Date(),
                    tracks: base
                )
            }
            return signatureStillValid ? base : []
        }
        categoryQueueTasks[categoryID] = task
        categoryQueueTaskIDs[categoryID] = taskID
        let base = await task.value
        if categoryQueueTaskIDs[categoryID] == taskID {
            categoryQueueTasks.removeValue(forKey: categoryID)
            categoryQueueTaskIDs.removeValue(forKey: categoryID)
            updateState { $0.preparingCategoryQueueIDs.remove(categoryID) }
        }
        guard !task.isCancelled, !Task.isCancelled else { return nil }
        return composeCategoryQueue(base: base ?? [], seedTracks: seedTracks)
    }

    /// Invalidates in-flight full-queue loads when the sources change or the
    /// store is reset. The memory cache is cleared separately by `reset()`.
    /// The caller clears `preparingCategoryQueueIDs` as part of its own state
    /// transition so cancelling does not publish a separate update.
    private func cancelCategoryQueueTasks() {
        for task in categoryQueueTasks.values {
            task.cancel()
        }
        categoryQueueTasks.removeAll()
        categoryQueueTaskIDs.removeAll()
    }

    private func cachedCategoryQueue(
        categoryID: String,
        signature: String,
        dayKey: String
    ) -> [Track]? {
        guard let entry = categoryQueueCache[categoryID],
              entry.signature == signature,
              entry.dayKey == dayKey,
              Date().timeIntervalSince(entry.storedAt) < categoryQueueCacheLifetime else {
            categoryQueueCache.removeValue(forKey: categoryID)
            return nil
        }
        return entry.tracks
    }

    private func buildFullCategoryQueue(
        category: HomeCategory,
        registry: SourceRegistry,
        token: Int,
        seedTracks: [Track]
    ) async -> [Track] {
        let interval = performanceSignposter.beginInterval("Category full queue load")
        defer { performanceSignposter.endInterval("Category full queue load", interval) }

        var seen: Set<String> = []
        var result: [Track] = []
        // The shelf already searched the primary category query, so reuse its
        // tracks and try the related queries first. The primary query only runs
        // again at the end when the target still is not filled.
        for track in seedTracks where track.kind == .remote {
            guard result.count < categoryQueueTarget else { break }
            if seen.insert(track.identityKey).inserted {
                result.append(track)
            }
        }
        let queries = Self.categoryQueueQueries(for: category.query)
        let orderedQueries = Array(queries.dropFirst()) + Array(queries.prefix(1))
        for query in orderedQueries {
            guard result.count < categoryQueueTarget,
                  !Task.isCancelled,
                  token == generation else { break }
            let outcome = await registry.searchAll(
                query: query,
                limitPerSource: categoryQueueLimitPerSource,
                includeDemo: false
            )
            guard !Task.isCancelled, token == generation else { break }
            for track in outcome.tracks where track.kind == .remote {
                guard result.count < categoryQueueTarget else { break }
                if seen.insert(track.identityKey).inserted {
                    result.append(track)
                }
            }
        }
        return result
    }

    private func composeCategoryQueue(base: [Track], seedTracks: [Track]) -> [Track] {
        var seen: Set<String> = []
        var result: [Track] = []
        for track in seedTracks where track.kind == .remote {
            guard result.count < categoryQueueTarget else { break }
            if seen.insert(track.identityKey).inserted {
                result.append(track)
            }
        }
        for track in base where track.kind == .remote {
            guard result.count < categoryQueueTarget else { break }
            if seen.insert(track.identityKey).inserted {
                result.append(track)
            }
        }
        return result
    }

    // MARK: - Chart recommendations

    func chartRank(for track: Track) -> Int? {
        chartRankByKey[track.identityKey]
    }

    /// Applies the shared chart snapshot immediately when one is cached, then
    /// refreshes it in the background if it is missing or older than the home
    /// TTL. The chart task runs after the category shelves so launch does not
    /// fan out every search at the same time.
    private func scheduleChartSnapshot(
        registry: SourceRegistry,
        token: Int,
        signature: String,
        dayKey: String
    ) {
        guard registry.onlineSourceCount > 0 else {
            clearChartRecommendations()
            return
        }

        let snapshot = ChartStore.shared.homeChartSnapshot(
            registry: registry,
            maxAge: chartSnapshotLifetime,
            allowStale: true
        )
        if let snapshot {
            applyChartSnapshot(snapshot, registry: registry)
            let isFresh = snapshot.dayKey == dayKey
                && Date().timeIntervalSince(snapshot.storedAt) < chartSnapshotLifetime
            if isFresh {
                performanceSignposter.emitEvent("Home chart snapshot hit")
                return
            }
        }

        chartTask = Task { [weak self] in
            guard let self else { return }
            if let categoryTask = self.categoryTask {
                await categoryTask.value
            }
            guard !Task.isCancelled, token == self.generation else { return }
            let refreshed = await ChartStore.shared.refreshHomeChartSnapshot(
                registry: registry,
                maxAge: self.chartSnapshotLifetime
            )
            guard !Task.isCancelled,
                  token == self.generation,
                  registry.homeSourceSignature == signature else { return }
            if let refreshed {
                self.applyChartSnapshot(refreshed, registry: registry)
            }
            self.chartTask = nil
        }
    }

    private func applyChartSnapshot(
        _ snapshot: HomeChartSnapshot,
        registry: SourceRegistry
    ) {
        guard snapshot.category == .hot,
              snapshot.signature == registry.homeSourceSignature else { return }

        var seen: Set<String> = []
        if let hero = state.hero {
            seen.insert(hero.identityKey)
        }
        var tracks: [Track] = []
        for entry in snapshot.entries where entry.track.kind == .remote {
            guard tracks.count < chartShelfLimit else { break }
            if seen.insert(entry.track.identityKey).inserted {
                tracks.append(entry.track)
            }
        }
        let shelf: HomeFeedSection?
        if tracks.isEmpty {
            shelf = nil
        } else {
            let sourceTitle = snapshot.source?.title ?? String(localized: "聚合榜")
            let fallbackNote = snapshot.isFallback ? String(localized: " · 聚合回退") : ""
            shelf = HomeFeedSection(
                id: "home-chart-hot",
                title: String(localized: "热歌榜"),
                subtitle: String(localized: "高信号热歌 · \(sourceTitle)\(fallbackNote)"),
                tracks: tracks,
                style: .shelf
            )
        }
        let ranks = snapshot.rankByKey
        updateState { state in
            state.chartRankByKey = ranks
            state.chartShelf = shelf
        }
    }

    private func clearChartRecommendations() {
        updateState { state in
            state.chartShelf = nil
            state.chartRankByKey = [:]
        }
    }

    private func applyDemoFallback(error: String?, updatedAt: Date) {
        var reasons: [String: String] = [:]
        for track in demo.recommended where reasons[track.identityKey] == nil {
            reasons[track.identityKey] = "今日热门"
        }
        let demoSection = HomeFeedSection(
            id: "home-demo",
            title: String(localized: "为你推荐"),
            subtitle: String(localized: "来自内置示例音源"),
            tracks: demo.recommended,
            style: .shelf
        )
        updateState { state in
            state.hero = demo.featured
            state.heroSourceName = SourceRegistry.builtinSourceName
            state.sections = [demoSection]
            state.isDemoFallback = true
            state.errorMessage = error
            state.categoryShelves = []
            state.isLoadingCategories = false
            state.chartShelf = nil
            state.chartRankByKey = [:]
            state.recommendationReasons = reasons
            state.dailyThemeTitle = String(localized: "内置示例")
            state.lastUpdated = updatedAt
            state.isLoading = false
        }
    }

    private func applyEmpty(error: String?, updatedAt: Date) {
        updateState { state in
            state.hero = nil
            state.heroSourceName = nil
            state.sections = []
            state.isDemoFallback = false
            state.errorMessage = error
            state.categoryShelves = []
            state.isLoadingCategories = false
            state.recommendationReasons = [:]
            state.chartShelf = nil
            state.chartRankByKey = [:]
            state.lastUpdated = updatedAt
            state.isLoading = false
        }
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
