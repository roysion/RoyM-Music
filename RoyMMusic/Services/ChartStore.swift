import Foundation
import Combine
import os

/// Loads official charts and builds the aggregated chart.
///
/// The aggregated chart is not hard-coded: it runs several real searches through
/// `SourceRegistry.searchAll(query:limitPerSource:includeDemo:false)` (enabled
/// JSON sources + enabled LX platform adapters + MusicFree plugins), merges identical songs by
/// `Track.identityKey`, and ranks them by:
///
/// 1. how many seed searches contained the song,
/// 2. the average position across those searches, and
/// 3. a small hash of `(local date, song identity)`.
///
/// The hash makes the order deterministic for a given day regardless of network
/// completion order, while still letting tied songs rotate from day to day.
/// Results are cached in memory for a short period; manual refresh bypasses the
/// cache. The hot aggregate is also written to a persisted, TTL-limited
/// `HomeChartSnapshot` so the home feed can render a chart shelf without
/// duplicating these searches. If an official endpoint fails, the store
/// automatically falls back to the aggregated result and labels the slot as a
/// fallback.
@MainActor
final class ChartStore: ObservableObject {
    /// Shared so the home feed and the Charts sheet reuse the same aggregate
    /// cache, in-flight aggregate work, and persisted hot-chart snapshot.
    static let shared = ChartStore()

    @Published private(set) var entries: [ChartEntry] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var note: String?
    @Published private(set) var chartTitle: String?
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var isFallback = false
    @Published private(set) var loadedSource: ChartSource?
    @Published private(set) var loadedCategory: ChartCategory?

    private struct CachedResult {
        let result: ChartResult
        let storedAt: Date
    }

    private struct SeedOutcome: Sendable {
        let index: Int
        let tracks: [Track]
        let failures: [SourceFailure]
    }

    private var cache: [String: CachedResult] = [:]
    private var aggregateTasks: [String: Task<ChartResult, Never>] = [:]
    private var activeToken = UUID()
    private let performanceSignposter = OSSignposter(
        subsystem: "com.roym.music",
        category: "Charts"
    )

    private var snapshotRecords: [String: HomeChartSnapshot] = [:]
    private var didLoadSnapshotRecords = false
    private static let snapshotCacheFile = "home-chart-snapshot-v1.json"
    private let snapshotStaleLifetime: TimeInterval = 24 * 60 * 60

    private let cacheLifetime: TimeInterval = 10 * 60
    private let officialLimit = 100
    private let aggregateLimit = 50
    private let aggregateLimitPerSource = 12

    // MARK: - Loading

    /// Loads one source/category slot. Cached results are used unless `force` is
    /// true. SwiftUI's `.task(id:)` cancels the surrounding task on selection
    /// changes; `activeToken` discards any result that finishes late.
    func load(
        source: ChartSource,
        category: ChartCategory,
        registry: SourceRegistry,
        force: Bool = false
    ) async {
        let token = UUID()
        activeToken = token
        let board = source.board(for: category)
        let usesAggregate = source == .aggregate || board.usesAggregate
        let signature = registry.homeSourceSignature
        let dayKey = Self.dayKey(for: Date())
        let officialKey = "official.\(source.rawValue).\(category.rawValue)"
        let aggregateKey = "aggregate.\(category.rawValue).\(dayKey).\(signature)"

        if !force {
            let key = usesAggregate ? aggregateKey : officialKey
            if let cached = cachedResult(for: key),
               !(usesAggregate && cached.entries.isEmpty) {
                guard activeToken == token else { return }
                loadedSource = source
                loadedCategory = category
                isLoading = false
                // A source change can make a cached official board playable
                // without refetching it. Refresh the Home snapshot in that
                // case so the shelf follows the new playability.
                if !usesAggregate, category == .hot,
                   canPlayOfficialChart(source: source, registry: registry),
                   !hasCurrentSnapshot(
                       signature: signature,
                       dayKey: dayKey,
                       sourceRaw: source.rawValue
                   ) {
                    recordSnapshot(cached, signature: signature, dayKey: dayKey)
                }
                if usesAggregate && source != .aggregate {
                    apply(repackageAggregate(cached, source: source, board: board, reason: nil))
                } else {
                    apply(cached)
                }
                return
            }
        }
        guard !Task.isCancelled, activeToken == token else { return }

        loadedSource = source
        loadedCategory = category
        isLoading = true
        errorMessage = nil
        entries = []
        note = nil
        isFallback = false
        chartTitle = board.officialTitle ?? board.title
        lastUpdated = nil
        defer {
            if activeToken == token {
                isLoading = false
            }
        }

        if usesAggregate {
            let aggregate = await aggregateResult(
                category: category,
                registry: registry,
                dayKey: dayKey,
                signature: signature,
                force: force
            )
            guard !Task.isCancelled, activeToken == token else { return }
            if source == .aggregate {
                apply(aggregate)
            } else {
                apply(
                    repackageAggregate(
                        aggregate,
                        source: source,
                        board: board,
                        reason: nil
                    )
                )
            }
            return
        }

        do {
            let result = try await PlatformCharts.officialChart(
                source: source,
                category: category,
                limit: officialLimit
            )
            guard !Task.isCancelled, activeToken == token else { return }
            cache[officialKey] = CachedResult(result: result, storedAt: Date())
            // Only let official rows reach the home shelf when an enabled
            // source can actually resolve the platform (LX adapter, JSON
            // source or a matching MusicFree plugin). JSON/MusicFree routes
            // are synthesized even when an LX adapter exists. Otherwise the
            // chart page can still browse the board, but Home stays playable.
            if category == .hot, canPlayOfficialChart(source: source, registry: registry) {
                recordSnapshot(result, signature: signature, dayKey: dayKey)
            }
            apply(result)
        } catch {
            guard !Task.isCancelled, activeToken == token else { return }
            let aggregate = await aggregateResult(
                category: category,
                registry: registry,
                dayKey: dayKey,
                signature: signature,
                force: false
            )
            guard !Task.isCancelled, activeToken == token else { return }
            let fallback = repackageAggregate(
                aggregate,
                source: source,
                board: board,
                reason: error.localizedDescription
            )
            apply(fallback)
            if aggregate.entries.isEmpty {
                errorMessage = String(
                    localized: "官方榜获取失败：\(error.localizedDescription)"
                )
            }
        }
    }

    /// Manual refresh: bypasses the in-memory cache.
    func refresh(
        source: ChartSource,
        category: ChartCategory,
        registry: SourceRegistry
    ) async {
        await load(source: source, category: category, registry: registry, force: true)
    }

    func clearCache() {
        cache.removeAll()
    }

    // MARK: - Home chart snapshot

    /// Returns the persisted hot-chart snapshot when it still belongs to the
    /// current source set. `allowStale` is used for failure fallback: a snapshot
    /// from earlier today (up to 24h old) can keep the home shelf useful while
    /// a fresh aggregate is unavailable.
    func homeChartSnapshot(
        registry: SourceRegistry,
        maxAge: TimeInterval,
        allowStale: Bool
    ) -> HomeChartSnapshot? {
        loadSnapshotRecordsIfNeeded()
        guard let snapshot = snapshotRecords[ChartCategory.hot.rawValue],
              snapshot.signature == registry.homeSourceSignature else {
            return nil
        }
        let age = Date().timeIntervalSince(snapshot.storedAt)
        let isFresh = snapshot.dayKey == Self.dayKey(for: Date()) && age < maxAge
        if isFresh {
            performanceSignposter.emitEvent("Chart snapshot cache hit")
            return snapshot
        }
        if allowStale, age < snapshotStaleLifetime {
            performanceSignposter.emitEvent("Chart snapshot stale fallback")
            return snapshot
        }
        return nil
    }

    /// Returns a fresh snapshot without touching the network when one exists.
    /// Otherwise this reuses the aggregate pipeline (and its in-flight work) so
    /// the home feed and Charts sheet never run identical hot-chart searches
    /// concurrently. On failure the last good snapshot is returned instead.
    func refreshHomeChartSnapshot(
        registry: SourceRegistry,
        maxAge: TimeInterval
    ) async -> HomeChartSnapshot? {
        if let fresh = homeChartSnapshot(registry: registry, maxAge: maxAge, allowStale: false) {
            return fresh
        }
        let signature = registry.homeSourceSignature
        let dayKey = Self.dayKey(for: Date())
        let result = await aggregateResult(
            category: .hot,
            registry: registry,
            dayKey: dayKey,
            signature: signature,
            force: false
        )
        guard !Task.isCancelled else { return nil }
        // A caller that joined another screen's in-flight task can resume
        // before that screen's aggregateResult has recorded the snapshot, so
        // record it here too. This keeps the home shelf deterministic.
        if !result.entries.isEmpty {
            recordSnapshot(result, signature: signature, dayKey: dayKey)
        }
        return homeChartSnapshot(registry: registry, maxAge: maxAge, allowStale: true)
    }

    private func loadSnapshotRecordsIfNeeded() {
        guard !didLoadSnapshotRecords else { return }
        didLoadSnapshotRecords = true
        let interval = performanceSignposter.beginInterval("Chart snapshot disk load")
        defer { performanceSignposter.endInterval("Chart snapshot disk load", interval) }
        if let stored = DiskStore.load(HomeChartSnapshots.self, from: Self.snapshotCacheFile) {
            snapshotRecords = stored.snapshots
        }
    }

    /// True when the persisted hot snapshot already belongs to this source,
    /// signature and day, so a cache hit does not need to rewrite it.
    private func hasCurrentSnapshot(
        signature: String,
        dayKey: String,
        sourceRaw: String
    ) -> Bool {
        loadSnapshotRecordsIfNeeded()
        guard let snapshot = snapshotRecords[ChartCategory.hot.rawValue] else {
            return false
        }
        return snapshot.signature == signature
            && snapshot.dayKey == dayKey
            && snapshot.sourceRaw == sourceRaw
    }

    private func recordSnapshot(
        _ result: ChartResult,
        signature: String,
        dayKey: String
    ) {
        guard result.category == .hot, !result.entries.isEmpty else { return }
        loadSnapshotRecordsIfNeeded()
        let snapshot = HomeChartSnapshot(
            categoryRaw: result.category.rawValue,
            sourceRaw: result.source.rawValue,
            signature: signature,
            dayKey: dayKey,
            storedAt: Date(),
            isFallback: result.isFallback,
            // Home only needs the top shelf and affinity ranks; keeping 50 rows
            // bounds the disk file and the synchronous decode on first access.
            entries: result.entries.prefix(50).map { entry in
                HomeChartSnapshot.Entry(
                    rank: entry.rank,
                    track: entry.track,
                    badge: entry.badge
                )
            }
        )
        snapshotRecords[result.category.rawValue] = snapshot
        let stored = HomeChartSnapshots(snapshots: snapshotRecords)
        let fileName = Self.snapshotCacheFile
        Task.detached(priority: .utility) {
            DiskStore.save(stored, to: fileName)
        }
    }

    // MARK: - Applying results

    private func apply(_ result: ChartResult) {
        entries = result.entries
        note = result.note
        chartTitle = result.chartTitle
        lastUpdated = result.updatedAt
        isFallback = result.isFallback
        errorMessage = nil
    }

    private func cachedResult(for key: String) -> ChartResult? {
        guard let entry = cache[key] else { return nil }
        guard Date().timeIntervalSince(entry.storedAt) < cacheLifetime else {
            cache.removeValue(forKey: key)
            return nil
        }
        return entry.result
    }

    /// Shared aggregate path used by both the Charts sheet and the home feed.
    /// Fresh results are cached for `cacheLifetime` and written into the
    /// persisted hot-chart snapshot; concurrent callers await the same task.
    private func aggregateResult(
        category: ChartCategory,
        registry: SourceRegistry,
        dayKey: String,
        signature: String,
        force: Bool
    ) async -> ChartResult {
        let key = "aggregate.\(category.rawValue).\(dayKey).\(signature)"
        if !force, let cached = cachedResult(for: key) {
            performanceSignposter.emitEvent("Chart aggregate cache hit")
            return cached
        }
        if !force, let task = aggregateTasks[key] {
            performanceSignposter.emitEvent("Chart aggregate joined in-flight")
            return await task.value
        }

        let interval = performanceSignposter.beginInterval("Chart aggregate load")
        defer { performanceSignposter.endInterval("Chart aggregate load", interval) }
        let result: ChartResult
        if force {
            let computed = await makeAggregateResult(
                category: category,
                registry: registry,
                dayKey: dayKey
            )
            // A cancelled forced load returns an empty placeholder; never let
            // that poison the shared cache for the next ten minutes.
            guard !Task.isCancelled else { return computed }
            result = computed
        } else {
            let task = Task {
                await self.makeAggregateResult(
                    category: category,
                    registry: registry,
                    dayKey: dayKey
                )
            }
            aggregateTasks[key] = task
            result = await task.value
            aggregateTasks.removeValue(forKey: key)
        }
        // An all-failed aggregate (empty entries) must not poison the cache
        // for ten minutes; the next open / pull-to-refresh should retry.
        if !result.entries.isEmpty {
            cache[key] = CachedResult(result: result, storedAt: Date())
        } else {
            cache.removeValue(forKey: key)
        }
        recordSnapshot(result, signature: signature, dayKey: dayKey)
        return result
    }

    /// Converts an aggregated base result into the slot the user is looking at,
    /// adding an honest note when the platform board itself is unavailable.
    private func repackageAggregate(
        _ base: ChartResult,
        source: ChartSource,
        board: ChartBoard,
        reason: String?
    ) -> ChartResult {
        var parts: [String] = []
        if let reason, !reason.isEmpty {
            parts.append(
                String(localized: "官方榜暂时无法加载（\(reason)），已回退到聚合结果。")
            )
        } else if board.isFallback {
            parts.append(
                String(
                    localized: "\(source.title)目前没有提供官方\(board.category.title)，这里显示聚合结果。"
                )
            )
        }
        if let baseNote = base.note, !baseNote.isEmpty {
            parts.append(baseNote)
        }
        return ChartResult(
            source: source,
            category: board.category,
            entries: base.entries,
            chartTitle: board.category.title,
            note: parts.isEmpty ? nil : parts.joined(separator: " "),
            // A board that simply has no official endpoint is not a
            // fallback due to failure; only an actual error reason is.
            isFallback: (reason?.isEmpty == false),
            updatedAt: base.updatedAt
        )
    }

    // MARK: - Aggregate chart

    private func makeAggregateResult(
        category: ChartCategory,
        registry: SourceRegistry,
        dayKey: String
    ) async -> ChartResult {
        let now = Date()
        let year = Int(dayKey.prefix(4)) ?? Calendar.current.component(.year, from: now)
        let seeds = category.seedQueries(year: year)
        let perSourceLimit = aggregateLimitPerSource

        let outcomes = await withTaskGroup(
            of: SeedOutcome.self,
            returning: [SeedOutcome].self
        ) { group in
            for (index, seed) in seeds.enumerated() {
                group.addTask { [registry] in
                    if Task.isCancelled {
                        return SeedOutcome(index: index, tracks: [], failures: [])
                    }
                    let outcome = await registry.searchAll(
                        query: seed,
                        limitPerSource: perSourceLimit,
                        includeDemo: false
                    )
                    return SeedOutcome(
                        index: index,
                        tracks: outcome.tracks,
                        failures: outcome.failures
                    )
                }
            }
            var collected: [SeedOutcome] = []
            for await outcome in group {
                collected.append(outcome)
            }
            return collected
        }

        guard !Task.isCancelled else {
            return ChartResult(
                source: .aggregate,
                category: category,
                entries: [],
                chartTitle: category.title,
                note: String(localized: "已取消加载。"),
                isFallback: false,
                updatedAt: now
            )
        }

        let sortedOutcomes = outcomes.sorted { $0.index < $1.index }
        var indexByKey: [String: Int] = [:]
        var tracks: [Track] = []
        var hits: [String: Int] = [:]
        var prominence: [String: Double] = [:]
        var failures: [String: String] = [:]

        for outcome in sortedOutcomes {
            for failure in outcome.failures where failures[failure.sourceName] == nil {
                failures[failure.sourceName] = failure.message
            }
            let count = outcome.tracks.count
            guard count > 0 else { continue }
            for (position, track) in outcome.tracks.enumerated() {
                let identity = track.identityKey
                let contribution = Double(count - position) / Double(count)
                if let index = indexByKey[identity] {
                    if let primary = track.primaryCandidate {
                        tracks[index].merge(candidate: primary)
                    }
                    for alternate in track.alternates {
                        tracks[index].merge(candidate: alternate)
                    }
                    hits[identity, default: 0] += 1
                    prominence[identity, default: 0] += contribution
                } else {
                    indexByKey[identity] = tracks.count
                    tracks.append(track)
                    hits[identity] = 1
                    prominence[identity] = contribution
                }
            }
        }

        let ranked = tracks.sorted { lhs, rhs in
            let leftKey = lhs.identityKey
            let rightKey = rhs.identityKey
            let leftHits = hits[leftKey] ?? 0
            let rightHits = hits[rightKey] ?? 0
            if leftHits != rightHits { return leftHits > rightHits }

            let leftScore = (prominence[leftKey] ?? 0)
                + Self.dailyUnit(dayKey: dayKey, identity: leftKey) * 0.35
            let rightScore = (prominence[rightKey] ?? 0)
                + Self.dailyUnit(dayKey: dayKey, identity: rightKey) * 0.35
            if leftScore != rightScore { return leftScore > rightScore }

            let leftDay = Self.stableHash(dayKey + "|" + leftKey)
            let rightDay = Self.stableHash(dayKey + "|" + rightKey)
            if leftDay != rightDay { return leftDay < rightDay }
            return lhs.id < rhs.id
        }

        let rankedEntries = ranked.prefix(aggregateLimit).enumerated().map { index, track in
            ChartEntry(
                rank: index + 1,
                track: track,
                badge: badge(for: track, registry: registry)
            )
        }

        var noteParts: [String] = []
        if !failures.isEmpty {
            let names = failures.keys.sorted()
            let sample = names.prefix(2).joined(separator: "、")
            let suffix = names.count > 2 ? String(localized: " 等") : ""
            noteParts.append(
                String(
                    localized: "\(names.count) 个音源本次搜索失败（\(sample)\(suffix)），聚合结果可能不完整。"
                )
            )
        }
        if rankedEntries.isEmpty {
            if registry.onlineSourceCount == 0 {
                noteParts.append(
                    String(localized: "还没有可用的在线音源。添加 JSON 音源、导入洛雪 JS 自定义源或 MusicFree 插件后即可生成聚合榜。")
                )
            } else {
                noteParts.append(
                    String(localized: "本次聚合搜索没有返回歌曲，可以下拉刷新重试。")
                )
            }
        }

        return ChartResult(
            source: .aggregate,
            category: category,
            entries: rankedEntries,
            chartTitle: category.title,
            note: noteParts.isEmpty ? nil : noteParts.joined(separator: " "),
            isFallback: false,
            updatedAt: Date()
        )
    }

    private func badge(for track: Track, registry: SourceRegistry) -> String? {
        if let sourceID = track.sourceID, let platform = LXPlatform.fromSourceID(sourceID) {
            return platform.shortTitle
        }
        return registry.displayName(for: track.sourceID)
    }

    private func canPlayOfficialChart(
        source: ChartSource,
        registry: SourceRegistry
    ) -> Bool {
        guard let platform = source.platform else { return false }
        return registry.canPlayPlatform(platform)
    }

    // MARK: - Deterministic daily ordering helpers

    private static func dayKey(for date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d",
            components.year ?? 0,
            components.month ?? 0,
            components.day ?? 0
        )
    }

    private static func dailyUnit(dayKey: String, identity: String) -> Double {
        Double(stableHash(dayKey + "|" + identity) % 10_000) / 10_000.0
    }

    /// FNV-1a 64-bit: stable across launches, unlike `Hasher`.
    private static func stableHash(_ value: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return hash
    }
}
