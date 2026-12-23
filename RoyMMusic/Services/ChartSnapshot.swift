import Foundation

/// A persisted, TTL-limited snapshot of a chart that the home feed can consume
/// without touching the network.
///
/// `ChartStore` owns writing it (after any real chart load or aggregate build)
/// and `HomeFeedStore` only reads it. That keeps the home hero / daily sections
/// off the chart loading path while still letting both screens share one chart
/// result instead of running the same searches twice.
struct HomeChartSnapshot: Codable, Sendable {
    struct Entry: Codable, Sendable, Hashable {
        let rank: Int
        let track: Track
        let badge: String?
    }

    let categoryRaw: String
    let sourceRaw: String
    let signature: String
    let dayKey: String
    let storedAt: Date
    let isFallback: Bool
    let entries: [Entry]

    var category: ChartCategory? { ChartCategory(rawValue: categoryRaw) }
    var source: ChartSource? { ChartSource(rawValue: sourceRaw) }

    /// Best (lowest) rank per song identity. Rows from different platforms can
    /// resolve to the same song, so the first occurrence should win.
    var rankByKey: [String: Int] {
        var result: [String: Int] = [:]
        for entry in entries {
            let key = entry.track.identityKey
            if let existing = result[key] {
                if entry.rank < existing { result[key] = entry.rank }
            } else {
                result[key] = entry.rank
            }
        }
        return result
    }
}

/// On-disk envelope so more chart slots can be added later without changing the
/// file format. Home currently only needs the hot chart, which keeps the file
/// small enough to decode synchronously on first access.
struct HomeChartSnapshots: Codable, Sendable {
    let snapshots: [String: HomeChartSnapshot]
}
