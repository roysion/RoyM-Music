import Foundation
import Combine

@MainActor
final class SearchService: ObservableObject {
    @Published private(set) var recentQueries: [String] = []

    private let registry: SourceRegistry

    init(registry: SourceRegistry) {
        self.registry = registry
        if let saved = DiskStore.load([String].self, from: "search-history.json") {
            recentQueries = saved
        }
    }

    func search(query: String) async -> SearchOutcome {
        await registry.searchAll(query: query, limitPerSource: 20)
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

    func reset() {
        recentQueries = []
        DiskStore.remove("search-history.json")
    }
}
