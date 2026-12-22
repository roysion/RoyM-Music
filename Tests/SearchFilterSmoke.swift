import Foundation

@main
struct SearchFilterSmoke {
    @MainActor
    static func main() async {
        do {
            try run()
            print("SEARCH_FILTER_SMOKE_OK")
        } catch {
            fputs("SEARCH_FILTER_SMOKE_FAILED \(error)\n", stderr)
            exit(1)
        }
    }

    @MainActor
    private static func run() throws {
        let service = SearchService(registry: SourceRegistry())
        service.clearSavedFilters()
        defer { service.clearSavedFilters() }

        let filter = SearchFilter(sourceID: "logic-source", quality: .lossless, duration: .short)
        guard let saved = service.saveFilter(
            named: "通勤无损",
            filter: filter,
            grouping: .artist
        ) else {
            throw SearchFilterSmokeError("saved filter was not created")
        }
        guard service.savedFilters.count == 1,
              saved.filter == filter,
              saved.grouping == .artist else {
            throw SearchFilterSmokeError("saved filter fields were not preserved")
        }

        let reloaded = SearchService(registry: SourceRegistry())
        guard reloaded.savedFilters.count == 1,
              reloaded.savedFilters.first?.filter == filter,
              reloaded.savedFilters.first?.grouping == .artist else {
            throw SearchFilterSmokeError("saved filter did not reload")
        }

        var updatedFilter = filter
        updatedFilter.quality = .high
        let updated = reloaded.saveFilter(
            named: "通勤无损",
            filter: updatedFilter,
            grouping: .album
        )
        guard updated != nil,
              reloaded.savedFilters.count == 1,
              reloaded.savedFilters.first?.filter == updatedFilter,
              reloaded.savedFilters.first?.grouping == .album else {
            throw SearchFilterSmokeError("same-name saved filter was not replaced in place")
        }

        let json = try JSONEncoder().encode(updatedFilter)
        let roundTripped = try JSONDecoder().decode(SearchFilter.self, from: json)
        guard roundTripped == updatedFilter else {
            throw SearchFilterSmokeError("search filter did not survive JSON round trip")
        }

        reloaded.deleteSavedFilter(id: saved.id)
        guard reloaded.savedFilters.isEmpty else {
            throw SearchFilterSmokeError("saved filter was not deleted")
        }
    }
}

struct SearchFilterSmokeError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
