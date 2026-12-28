import Foundation
import Combine

@MainActor
final class SearchService: ObservableObject {
    /// Suggested searches shown on the discovery screen. Purely local; tapping one
    /// fills the search field and starts the query.
    static let hotQueries: [String] = ["周杰伦", "林俊杰", "邓紫棋", "晴天", "新歌", "经典"]

    @Published private(set) var recentQueries: [String] = []
    @Published private(set) var savedFilters: [SavedSearchFilter] = []

    private let registry: SourceRegistry
    private static let savedFiltersFile = "search-filters.json"

    init(registry: SourceRegistry) {
        self.registry = registry
        if let saved = DiskStore.load([String].self, from: "search-history.json") {
            recentQueries = saved
        }
        if let saved = DiskStore.load([SavedSearchFilter].self, from: Self.savedFiltersFile) {
            savedFilters = saved
        }
    }

    func search(query: String, limitPerSource: Int = 20) async -> SearchOutcome {
        await registry.searchAll(
            query: query,
            limitPerSource: max(1, min(100, limitPerSource))
        )
    }

    func remember(_ query: String) {
        let trimmed = query.lxTrimmed
        guard !trimmed.isEmpty else { return }
        recentQueries.removeAll { $0.lxFolded == trimmed.lxFolded }
        recentQueries.insert(trimmed, at: 0)
        if recentQueries.count > 10 {
            recentQueries = Array(recentQueries.prefix(10))
        }
        DiskStore.save(recentQueries, to: "search-history.json")
    }

    func removeRecent(_ query: String) {
        recentQueries.removeAll { $0 == query }
        DiskStore.save(recentQueries, to: "search-history.json")
    }

    func clearRecent() {
        recentQueries = []
        DiskStore.save(recentQueries, to: "search-history.json")
    }

    // MARK: - Saved filters

    /// Saves the current filter/grouping presets under a display name. Saving an
    /// existing name (case/width-insensitive) replaces that preset and moves it
    /// to the top. The list is persisted to `search-filters.json`.
    @discardableResult
    func saveFilter(
        named name: String,
        filter: SearchFilter,
        grouping: SearchGrouping
    ) -> SavedSearchFilter? {
        let trimmed = name.lxTrimmed
        guard !trimmed.isEmpty else { return nil }
        let now = Date()

        if let index = savedFilters.firstIndex(where: { $0.name.lxFolded == trimmed.lxFolded }) {
            var saved = savedFilters.remove(at: index)
            saved.name = trimmed
            saved.filter = filter
            saved.grouping = grouping
            saved.updatedAt = now
            savedFilters.insert(saved, at: 0)
            DiskStore.save(savedFilters, to: Self.savedFiltersFile)
            return saved
        }

        let saved = SavedSearchFilter(
            name: trimmed,
            filter: filter,
            grouping: grouping,
            createdAt: now,
            updatedAt: now
        )
        savedFilters.insert(saved, at: 0)
        if savedFilters.count > 30 {
            savedFilters = Array(savedFilters.prefix(30))
        }
        DiskStore.save(savedFilters, to: Self.savedFiltersFile)
        return saved
    }

    func deleteSavedFilter(id: UUID) {
        savedFilters.removeAll { $0.id == id }
        DiskStore.save(savedFilters, to: Self.savedFiltersFile)
    }

    func clearSavedFilters() {
        savedFilters = []
        DiskStore.remove(Self.savedFiltersFile)
    }

    func reset() {
        recentQueries = []
        savedFilters = []
        DiskStore.remove("search-history.json")
        DiskStore.remove(Self.savedFiltersFile)
    }
}

// MARK: - Result filtering

/// Duration buckets for the result filter. Boundaries are inclusive at the upper
/// end so "3 分钟以内" covers 0–180s, "3–5 分钟" covers 180–300s and "5 分钟以上"
/// covers anything longer.
enum SearchDurationFilter: String, CaseIterable, Identifiable, Hashable, Codable, Sendable {
    case any
    case short
    case medium
    case long

    var id: String { rawValue }

    var title: String {
        switch self {
        case .any: return String(localized: "全部时长")
        case .short: return String(localized: "3 分钟以内")
        case .medium: return String(localized: "3–5 分钟")
        case .long: return String(localized: "5 分钟以上")
        }
    }

    func matches(_ duration: TimeInterval?) -> Bool {
        switch self {
        case .any:
            return true
        case .short:
            guard let duration, duration.isFinite, duration > 0 else { return false }
            return duration <= 180
        case .medium:
            guard let duration, duration.isFinite else { return false }
            return duration > 180 && duration <= 300
        case .long:
            guard let duration, duration.isFinite else { return false }
            return duration > 300
        }
    }
}

/// Quality floor for the result filter. A track matches when its best advertised
/// quality is at least the selected level. Tracks without quality metadata are
/// hidden while a quality filter is active.
enum SearchQualityFilter: String, CaseIterable, Identifiable, Hashable, Codable, Sendable {
    case any
    case standard
    case high
    case lossless
    case hiRes

    var id: String { rawValue }

    var title: String {
        switch self {
        case .any: return String(localized: "全部音质")
        case .standard: return String(localized: "标准及以上")
        case .high: return String(localized: "高品质及以上")
        case .lossless: return String(localized: "无损及以上")
        case .hiRes: return "Hi-Res"
        }
    }

    var floor: AudioQuality? {
        switch self {
        case .any: return nil
        case .standard: return .standard
        case .high: return .high
        case .lossless: return .lossless
        case .hiRes: return .hiRes
        }
    }

    func matches(_ track: Track) -> Bool {
        guard let floor else { return true }
        guard let best = track.bestAvailableQuality else { return false }
        return best.rank >= floor.rank
    }
}

extension Track {
    /// Highest quality advertised by the primary candidate or any alternate.
    var bestAvailableQuality: AudioQuality? {
        var result: AudioQuality?
        for quality in qualities {
            if result == nil || quality.rank > (result?.rank ?? -1) {
                result = quality
            }
        }
        for alternate in alternates {
            for quality in alternate.qualities {
                if result == nil || quality.rank > (result?.rank ?? -1) {
                    result = quality
                }
            }
        }
        return result
    }

    /// Source IDs that may be able to serve this track, primary first.
    var searchableSourceIDs: [String] {
        if kind == .demo { return [MusicSourceConfig.demoSourceID] }
        var seen = Set<String>()
        var ids: [String] = []
        for candidate in allCandidates where seen.insert(candidate.sourceID).inserted {
            ids.append(candidate.sourceID)
        }
        if let sourceID, seen.insert(sourceID).inserted {
            ids.append(sourceID)
        }
        return ids
    }
}

/// Applies platform/source, quality and duration constraints to already-fetched
/// search results. Filtering never triggers a network request.
struct SearchFilter: Equatable, Hashable, Codable, Sendable {
    var sourceID: String?
    var quality: SearchQualityFilter = .any
    var duration: SearchDurationFilter = .any

    var isActive: Bool {
        sourceID != nil || quality != .any || duration != .any
    }

    var activeCount: Int {
        (sourceID == nil ? 0 : 1) + (quality == .any ? 0 : 1) + (duration == .any ? 0 : 1)
    }

    mutating func reset() {
        sourceID = nil
        quality = .any
        duration = .any
    }

    func matches(_ track: Track) -> Bool {
        if let sourceID, !track.searchableSourceIDs.contains(sourceID) {
            return false
        }
        guard quality.matches(track) else { return false }
        return duration.matches(track.duration)
    }
}

/// How search results are grouped in the results list. Grouping is applied after
/// the existing source/quality/duration filters and never changes the query.
enum SearchGrouping: String, CaseIterable, Identifiable, Hashable, Codable, Sendable {
    case none
    case artist
    case album
    case source

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return String(localized: "不分组")
        case .artist: return String(localized: "按歌手")
        case .album: return String(localized: "按专辑")
        case .source: return String(localized: "按音源")
        }
    }
}

/// A named, persisted combination of the existing `SearchFilter` plus a result
/// grouping mode. The search query itself is intentionally not stored.
struct SavedSearchFilter: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var name: String
    var filter: SearchFilter
    var grouping: SearchGrouping
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        filter: SearchFilter,
        grouping: SearchGrouping,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.filter = filter
        self.grouping = grouping
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    var summary: String {
        var parts: [String] = []
        if filter.sourceID != nil {
            parts.append(String(localized: "指定音源"))
        }
        if filter.quality != .any {
            parts.append(filter.quality.title)
        }
        if filter.duration != .any {
            parts.append(filter.duration.title)
        }
        if grouping != .none {
            parts.append(grouping.title)
        }
        return parts.isEmpty ? String(localized: "无筛选条件") : parts.joined(separator: " · ")
    }
}
