import Foundation
import Darwin

/// Live smoke test for the official chart endpoints. Each official board is
/// fetched through the same `PlatformCharts` code used by the app, then the
/// resulting Track / LXTrackPayload shape is validated.
@main
struct ChartSmoke {
    static func main() async {
        var failures = 0
        var tested = 0
        var skipped = 0

        for source in ChartSource.allCases where source != .aggregate {
            for category in ChartCategory.allCases {
                let board = source.board(for: category)
                guard !board.usesAggregate else {
                    skipped += 1
                    print("CHART_SKIP \(source.rawValue) \(category.rawValue) aggregate-fallback")
                    continue
                }
                do {
                    let result = try await PlatformCharts.officialChart(
                        source: source,
                        category: category,
                        limit: 5
                    )
                    guard let first = result.entries.first else {
                        throw ChartSmokeError("\(source.rawValue)/\(category.rawValue) returned no entries")
                    }
                    guard first.rank == 1,
                          !first.track.title.isEmpty,
                          !first.track.artist.isEmpty,
                          first.track.kind == .remote else {
                        throw ChartSmokeError(
                            "invalid first track for \(source.rawValue)/\(category.rawValue): \(first.track)"
                        )
                    }
                    guard let payload = first.track.lx,
                          let platform = source.platform,
                          payload.platform == platform,
                          !payload.musicInfoJSON.isEmpty else {
                        throw ChartSmokeError(
                            "missing LXTrackPayload for \(source.rawValue)/\(category.rawValue)"
                        )
                    }
                    guard let musicInfo = try JSONSerialization.jsonObject(
                        with: Data(payload.musicInfoJSON.utf8)
                    ) as? [String: Any],
                        musicInfo["songmid"] != nil,
                        musicInfo["source"] as? String == platform.rawValue else {
                        throw ChartSmokeError(
                            "invalid musicInfo for \(source.rawValue)/\(category.rawValue)"
                        )
                    }
                    guard result.entries.contains(where: { $0.track.coverURL != nil }) else {
                        throw ChartSmokeError(
                            "no cover URLs for \(source.rawValue)/\(category.rawValue)"
                        )
                    }
                    guard let chartTitle = result.chartTitle, !chartTitle.isEmpty else {
                        throw ChartSmokeError(
                            "empty chart title for \(source.rawValue)/\(category.rawValue)"
                        )
                    }
                    print(
                        "CHART_OK \(source.rawValue) \(category.rawValue) "
                            + "count=\(result.entries.count) title=\(chartTitle) "
                            + "first=\(first.track.title) - \(first.track.artist) "
                            + "id=\(first.track.remoteID ?? "nil")"
                    )
                    tested += 1
                } catch {
                    failures += 1
                    print(
                        "CHART_FAILED \(source.rawValue) \(category.rawValue) "
                            + "\(error.localizedDescription)"
                    )
                }
            }
        }

        if tested == 0 {
            print("CHART_SMOKE_NO_ENDPOINTS")
            exit(1)
        }
        if failures > 0 {
            print("CHART_SMOKE_FAILED \(failures) tested=\(tested) skipped=\(skipped)")
            exit(1)
        }
        print("CHART_SMOKE_OK tested=\(tested) skipped=\(skipped)")
    }
}

private struct ChartSmokeError: LocalizedError {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? { message }
}
