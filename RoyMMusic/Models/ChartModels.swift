import Foundation

/// The four categories shared by the aggregated chart and the platform tabs.
enum ChartCategory: String, CaseIterable, Identifiable, Hashable, Sendable {
    case hot
    case fresh
    case rising
    case classic

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hot: return String(localized: "热歌榜")
        case .fresh: return String(localized: "新歌榜")
        case .rising: return String(localized: "飙升榜")
        case .classic: return String(localized: "经典榜")
        }
    }

    var symbolName: String {
        switch self {
        case .hot: return "flame.fill"
        case .fresh: return "sparkles"
        case .rising: return "chart.line.uptrend.xyaxis"
        case .classic: return "clock.arrow.circlepath"
        }
    }

    /// The built-in platform search needs a keyword, so the aggregated chart runs
    /// several real searches and merges their results. A song that appears in more
    /// seed searches ranks higher; `ChartStore` does the deterministic daily sort.
    func seedQueries(year: Int) -> [String] {
        switch self {
        case .hot:
            return ["热门歌曲", "热歌", "流行歌曲"]
        case .fresh:
            return ["新歌", "\(year)新歌", "最新歌曲"]
        case .rising:
            return ["飙升歌曲", "网络热歌", "抖音热歌"]
        case .classic:
            return ["经典老歌", "怀旧金曲", "经典歌曲"]
        }
    }
}

/// A selectable chart provider. `.aggregate` merges the built-in platform search
/// across all enabled sources, while the other cases map to the six LX platform
/// adapters used by the rest of the app.
enum ChartSource: String, CaseIterable, Identifiable, Hashable, Sendable {
    case aggregate
    case kuwo
    case kugou
    case qq
    case netease
    case migu
    case soda

    var id: String { rawValue }

    var title: String {
        switch self {
        case .aggregate: return String(localized: "聚合榜")
        case .kuwo: return String(localized: "酷我音乐")
        case .kugou: return String(localized: "酷狗音乐")
        case .qq: return String(localized: "QQ音乐")
        case .netease: return String(localized: "网易云音乐")
        case .migu: return String(localized: "咪咕音乐")
        case .soda: return String(localized: "汽水音乐")
        }
    }

    var shortTitle: String {
        switch self {
        case .aggregate: return String(localized: "聚合榜")
        case .kuwo: return String(localized: "酷我")
        case .kugou: return String(localized: "酷狗")
        case .qq: return String(localized: "QQ音乐")
        case .netease: return String(localized: "网易云")
        case .migu: return String(localized: "咪咕")
        case .soda: return String(localized: "汽水")
        }
    }

    var symbolName: String {
        switch self {
        case .aggregate: return "sparkles"
        case .kuwo: return "waveform"
        case .kugou: return "music.note"
        case .qq: return "music.note.list"
        case .netease: return "music.quarternote.3"
        case .migu: return "dot.radiowaves.left.and.right"
        case .soda: return "bubbles.and.sparkles"
        }
    }

    /// Brand-ish tints for the source chips. The shared accent is still used for
    /// selected controls, so these are only decorative.
    var tintHex: String {
        switch self {
        case .aggregate: return "#8B5CF6"
        case .kuwo: return "#FF7A45"
        case .kugou: return "#2F9BFF"
        case .qq: return "#22C55E"
        case .netease: return "#FF4D4F"
        case .migu: return "#FF4FA3"
        case .soda: return "#4FF259"
        }
    }

    var platform: LXPlatform? {
        switch self {
        case .aggregate: return nil
        case .kuwo: return .kw
        case .kugou: return .kg
        case .qq: return .tx
        case .netease: return .wy
        case .migu: return .mg
        case .soda: return .qs
        }
    }

    var isOfficial: Bool { self != .aggregate }

    /// The four category slots for this source.
    ///
    /// Official board identifiers were checked against the live platform APIs on
    /// 2026-12-27. When a platform does not publish an official board for a slot
    /// (the "classic" slot for 酷狗/QQ/网易云/咪咕, and the "rising"/"classic"
    /// slots for 汽水), the slot is flagged as an aggregate fallback instead of
    /// being mapped to an unrelated board. `ChartStore` fills those slots from
    /// the aggregated chart and the UI labels them as `聚合回退`.
    func boards() -> [ChartBoard] {
        switch self {
        case .aggregate:
            return ChartCategory.allCases.map { aggregateBoard($0) }
        case .kuwo:
            return [
                officialBoard(.hot, id: "16", title: String(localized: "酷我热歌榜")),
                officialBoard(.fresh, id: "17", title: String(localized: "酷我新歌榜")),
                officialBoard(.rising, id: "93", title: String(localized: "酷我飙升榜")),
                officialBoard(.classic, id: "26", title: String(localized: "经典怀旧榜"))
            ]
        case .kugou:
            return [
                officialBoard(.hot, id: "8888", title: "TOP500"),
                officialBoard(.fresh, id: "74534", title: String(localized: "新歌榜")),
                officialBoard(.rising, id: "6666", title: String(localized: "飙升榜")),
                aggregateBoard(.classic)
            ]
        case .qq:
            return [
                officialBoard(.hot, id: "26", title: String(localized: "热歌榜")),
                officialBoard(.fresh, id: "27", title: String(localized: "新歌榜")),
                officialBoard(.rising, id: "62", title: String(localized: "飙升榜")),
                aggregateBoard(.classic)
            ]
        case .netease:
            return [
                officialBoard(.hot, id: "3778678", title: String(localized: "热歌榜")),
                officialBoard(.fresh, id: "3779629", title: String(localized: "新歌榜")),
                officialBoard(.rising, id: "19723756", title: String(localized: "飙升榜")),
                aggregateBoard(.classic)
            ]
        case .migu:
            return [
                officialBoard(.hot, id: "27186466", title: String(localized: "尖叫热歌榜")),
                officialBoard(.fresh, id: "27553319", title: String(localized: "新歌榜")),
                officialBoard(.rising, id: "83049116", title: String(localized: "飙升榜")),
                aggregateBoard(.classic)
            ]
        case .soda:
            // Soda only publishes 热歌榜 and 新歌榜 for the four category slots.
            // Its other official boards (欧美榜 7061475546400005410 and
            // 音乐人歌曲榜 7415959718721494311) do not match the remaining
            // categories, so those slots stay honest aggregate fallbacks
            // instead of being mislabeled.
            return [
                officialBoard(.hot, id: "7036274230471712007", title: String(localized: "热歌榜")),
                officialBoard(.fresh, id: "7060812597884869927", title: String(localized: "新歌榜")),
                aggregateBoard(.rising),
                aggregateBoard(.classic)
            ]
        }
    }

    func board(for category: ChartCategory) -> ChartBoard {
        boards().first { $0.category == category } ?? aggregateBoard(category)
    }

    private func officialBoard(
        _ category: ChartCategory,
        id: String,
        title: String
    ) -> ChartBoard {
        ChartBoard(
            source: self,
            category: category,
            boardID: id,
            officialTitle: title,
            usesAggregate: false,
            isFallback: false
        )
    }

    private func aggregateBoard(_ category: ChartCategory) -> ChartBoard {
        ChartBoard(
            source: self,
            category: category,
            boardID: nil,
            officialTitle: nil,
            usesAggregate: true,
            isFallback: self != .aggregate
        )
    }
}

/// One tab in the chart picker. A board either points at a real platform board
/// (`boardID` + `officialTitle`) or is filled by the aggregated chart.
struct ChartBoard: Identifiable, Hashable, Sendable {
    let source: ChartSource
    let category: ChartCategory
    let boardID: String?
    let officialTitle: String?
    let usesAggregate: Bool
    let isFallback: Bool

    var id: String { "\(source.rawValue).\(category.rawValue)" }

    /// Category label used by the compact tab chip.
    var title: String { category.title }

    /// Real platform board name when one exists.
    var displayTitle: String {
        if let officialTitle, !officialTitle.isEmpty { return officialTitle }
        return category.title
    }

    var badgeText: String? {
        if isFallback { return String(localized: "聚合") }
        return nil
    }
}

/// A ranked chart row. `badge` is used by the aggregated chart to show which
/// platform/source contributed the song; official charts leave it empty.
struct ChartEntry: Identifiable, Hashable, Sendable {
    let rank: Int
    let track: Track
    let badge: String?

    var id: String { "\(rank)|\(track.id)" }
}

/// The result of loading one source/category slot.
struct ChartResult: Sendable {
    let source: ChartSource
    let category: ChartCategory
    let entries: [ChartEntry]
    let chartTitle: String?
    let note: String?
    let isFallback: Bool
    let updatedAt: Date
}
