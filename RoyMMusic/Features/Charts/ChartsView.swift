import SwiftUI
import Foundation

/// Self-contained charts page: aggregated chart (built from the app's real
/// platform search) plus official platform boards.
///
/// Required environment objects:
/// - `SettingsStore` (accent/theme + used by shared design components)
/// - `PlaybackController` (row/play-all playback)
/// - `SourceRegistry` (aggregated search + online source state)
///
/// The view has no dependency on `AppModel` or the navigation stack, so it can be
/// pushed onto a `NavigationStack` or presented in a sheet. Pass `onClose` when
/// presenting modally to show a close button; the sheet can also just be swiped
/// down. `ChartsView` uses the shared `ChartStore` so the home feed can reuse
/// the aggregate result and persisted hot-chart snapshot.
struct ChartsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var registry: SourceRegistry

    // Shared with the home feed: aggregate results, in-flight work, and the
    // persisted hot-chart snapshot stay consistent and are not fetched twice.
    @StateObject private var store = ChartStore.shared
    @State private var source: ChartSource = .aggregate
    @State private var category: ChartCategory = .hot

    private let onClose: (() -> Void)?

    init(onClose: (() -> Void)? = nil) {
        self.onClose = onClose
    }

    var body: some View {
        ZStack {
            AuroraBackground()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    header
                    sourcePicker
                    categoryPicker
                    boardCard
                    content
                    footer
                }
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .padding(.bottom, 30)
            }
            .scrollIndicators(.hidden)
            .refreshable {
                await load(force: true)
            }
        }
        .task(id: requestKey) {
            await load(force: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            Task { await load(force: true) }
        }
    }

    // MARK: - Selection state

    private var currentBoard: ChartBoard {
        source.board(for: category)
    }

    private var isSelectionSettled: Bool {
        store.loadedSource == source && store.loadedCategory == category
    }

    private var displayedEntries: [ChartEntry] {
        isSelectionSettled ? store.entries : []
    }

    /// Reloads when the selection changes, and also when online sources change
    /// while an aggregate-backed slot is visible.
    private var requestKey: String {
        if currentBoard.usesAggregate {
            return "\(source.rawValue)|\(category.rawValue)|\(registry.homeSourceSignature)"
        }
        return "\(source.rawValue)|\(category.rawValue)"
    }

    /// Official chart tracks resolve through the LX custom source for the same
    /// platform. Without such a script the board is still useful to browse, but
    /// the UI should say why playback may not work yet.
    private var platformPlaybackAvailable: Bool {
        guard let platform = source.platform else { return true }
        return registry.lxSources?.qualities(for: platform).isEmpty == false
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("排行榜")
                    .font(LXFont.display(32))
                    .foregroundStyle(LXPalette.textPrimary)
                Text(headerSubtitle)
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                LXIconButton(
                    systemName: "arrow.clockwise",
                    tint: store.isLoading ? LXPalette.textTertiary : LXPalette.textPrimary
                ) {
                    Task { await load(force: true) }
                }
                .disabled(store.isLoading)
                .accessibilityLabel("刷新榜单")

                if let onClose {
                    LXIconButton(systemName: "xmark") {
                        onClose()
                    }
                    .accessibilityLabel("关闭排行榜")
                }
            }
        }
    }

    private var headerSubtitle: String {
        if source == .aggregate {
            return registry.onlineSourceCount > 0
                ? String(
                    localized: "聚合 \(registry.onlineSourceCount) 个在线音源 · 每日稳定排序"
                )
                : String(localized: "还没有可用的在线音源")
        }
        if currentBoard.usesAggregate || store.isFallback {
            return String(localized: "\(source.title) · 聚合回退")
        }
        if !platformPlaybackAvailable {
            return String(localized: "\(source.title) · 导入洛雪 JS 音源后即可播放")
        }
        return String(localized: "平台官方榜单 · 点击歌曲即可播放")
    }

    // MARK: - Pickers

    private var sourcePicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ChartSource.allCases) { item in
                    Button {
                        selectSource(item)
                    } label: {
                        sourceChip(item)
                    }
                    .buttonStyle(PressableButtonStyle(scale: 0.96))
                    .accessibilityLabel(
                        source == item
                            ? String(localized: "\(item.title)，已选择")
                            : item.title
                    )
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func sourceChip(_ item: ChartSource) -> some View {
        let selected = source == item
        return HStack(spacing: 6) {
            Image(systemName: item.symbolName)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(selected ? Color.white : Color(hex: item.tintHex))
            Text(item.shortTitle)
                .font(LXFont.caption(12, weight: .semibold))
                .foregroundStyle(selected ? Color.white : LXPalette.textPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background {
            if selected {
                Capsule().fill(settings.settings.accent.gradient)
            } else {
                Capsule().fill(LXPalette.card.opacity(0.72))
            }
        }
        .overlay {
            Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
        }
    }

    private var categoryPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ChartCategory.allCases) { item in
                    Button {
                        selectCategory(item)
                    } label: {
                        categoryChip(item)
                    }
                    .buttonStyle(PressableButtonStyle(scale: 0.96))
                    .accessibilityLabel(
                        category == item
                            ? String(localized: "\(item.title)，已选择")
                            : item.title
                    )
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func categoryChip(_ item: ChartCategory) -> some View {
        let selected = category == item
        let board = source.board(for: item)
        return HStack(spacing: 5) {
            Image(systemName: item.symbolName)
                .font(.system(size: 11, weight: .semibold))
            Text(item.title)
                .font(LXFont.caption(12, weight: .semibold))
            if let badge = board.badgeText {
                Text(badge)
                    .font(LXFont.caption(9, weight: .bold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.white.opacity(selected ? 0.22 : 0.10)))
            }
        }
        .foregroundStyle(selected ? Color.white : LXPalette.textSecondary)
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background {
            if selected {
                Capsule().fill(settings.settings.accent.gradient)
            } else {
                Capsule().fill(LXPalette.card.opacity(0.45))
            }
        }
        .overlay {
            Capsule().strokeBorder(
                selected ? Color.white.opacity(0.20) : Color.white.opacity(0.12),
                lineWidth: 0.8
            )
        }
    }

    // MARK: - Board summary

    private var boardCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                SourceIcon(
                    symbol: source.symbolName,
                    tint: Color(hex: source.tintHex),
                    size: 44
                )

                VStack(alignment: .leading, spacing: 3) {
                    Text(boardHeading)
                        .font(LXFont.title(20))
                        .foregroundStyle(LXPalette.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(boardSubtitle)
                        .font(LXFont.caption(12))
                        .foregroundStyle(LXPalette.textSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 6)

                if store.isLoading || !isSelectionSettled {
                    ProgressView()
                        .tint(LXPalette.textSecondary)
                        .scaleEffect(0.85)
                } else {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("\(displayedEntries.count) 首")
                            .font(LXFont.caption(12, weight: .semibold))
                            .foregroundStyle(LXPalette.textSecondary)
                            .monospacedDigit()
                        if let updated = store.lastUpdated {
                            Text("更新于 \(updated.formatted(date: .omitted, time: .shortened))")
                                .font(LXFont.caption(10))
                                .foregroundStyle(LXPalette.textTertiary)
                                .lineLimit(1)
                        }
                    }
                }
            }

            if isSelectionSettled, let note = store.note, !note.isEmpty {
                noteBanner(note)
            }

            if !store.isLoading, isSelectionSettled, let first = displayedEntries.first {
                HStack(spacing: 10) {
                    ChartPlayAllButton(entries: displayedEntries)

                    Text("从第 1 首《\(first.track.title)》开始播放")
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.textTertiary)
                        .lineLimit(1)

                    Spacer(minLength: 0)
                }
            }
        }
        .padding(16)
        .lxGlass(radius: 26)
    }

    private var boardHeading: String {
        let resolvedTitle = store.chartTitle.flatMap { $0.isEmpty ? nil : $0 }
            ?? currentBoard.displayTitle
        if source == .aggregate {
            return String(localized: "聚合榜 · \(category.title)")
        }
        if currentBoard.usesAggregate {
            return String(localized: "\(source.title) · \(category.title)")
        }
        return String(localized: "\(source.title) · \(resolvedTitle)")
    }

    private var boardSubtitle: String {
        if source == .aggregate {
            let count = registry.onlineSourceCount
            return count > 0
                ? String(
                    localized: "由 \(count) 个在线音源的搜索结果合并生成，相同歌曲自动合并"
                )
                : String(localized: "聚合榜只使用在线音源的真实搜索结果")
        }
        if currentBoard.usesAggregate {
            return String(
                localized: "该平台未提供官方\(category.title)，当前为聚合结果"
            )
        }
        if store.isFallback {
            return String(localized: "官方榜暂时不可用 · 当前为聚合结果")
        }
        if !platformPlaybackAvailable {
            return String(
                localized: "尚未导入支持该平台的洛雪 JS 音源 · 可查看榜单，导入后即可播放"
            )
        }
        return String(localized: "平台官方榜单 · 点击歌曲即可播放")
    }

    private func noteBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: store.isFallback ? "arrow.triangle.merge" : "info.circle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(store.isFallback ? LXPalette.warning : LXPalette.textSecondary)
                .padding(.top, 1)
            Text(AppLocalization.string(message))
                .font(LXFont.caption(11))
                .foregroundStyle(LXPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(2)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(LXPalette.card.opacity(0.35))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    store.isFallback ? LXPalette.warning.opacity(0.35) : LXPalette.stroke,
                    lineWidth: 0.8
                )
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if store.isLoading || !isSelectionSettled {
            ChartSkeletonView()
        } else if displayedEntries.isEmpty {
            emptyView
        } else {
            chartList
        }
    }

    private var emptyView: some View {
        EmptyStateView(
            icon: emptyIcon,
            title: emptyTitle,
            message: emptyMessage,
            actionTitle: "重新加载",
            action: {
                Task { await load(force: true) }
            }
        )
    }

    private var emptyIcon: String {
        if store.errorMessage != nil { return "wifi.slash" }
        if source == .aggregate && registry.onlineSourceCount == 0 {
            return "antenna.radiowaves.left.and.right"
        }
        return "music.note.list"
    }

    private var emptyTitle: String {
        if store.errorMessage != nil { return String(localized: "榜单暂时无法加载") }
        if source == .aggregate && registry.onlineSourceCount == 0 {
            return String(localized: "还没有可用的在线音源")
        }
        if currentBoard.usesAggregate && source != .aggregate {
            return String(localized: "聚合结果暂时为空")
        }
        return String(localized: "暂时没有榜单内容")
    }

    private var emptyMessage: String {
        if let error = store.errorMessage {
            if let note = store.note, !note.isEmpty {
                return "\(AppLocalization.string(error)) \(AppLocalization.string(note))"
            }
            return AppLocalization.string(error)
        }
        if let note = store.note, !note.isEmpty {
            return AppLocalization.string(note)
        }
        if source == .aggregate {
            if registry.onlineSourceCount == 0 {
                return String(
                    localized: "聚合榜只使用在线音源的真实搜索结果，不包含内置示例曲目。添加 JSON 音源或导入洛雪 JS 自定义源后即可生成。"
                )
            }
            return String(localized: "本次搜索没有找到歌曲，可以下拉刷新或稍后再试。")
        }
        return String(localized: "平台官方接口暂时没有返回歌曲，可以点击重新加载再试一次。")
    }

    private var chartList: some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(displayedEntries.enumerated()), id: \.element.id) { index, entry in
                ChartRow(entry: entry, entries: displayedEntries)
                if index < displayedEntries.count - 1 {
                    Divider()
                        .overlay(LXPalette.divider)
                        .padding(.leading, 98)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .lxGlass(radius: 26)
    }

    private var footer: some View {
        Text(footerText)
            .font(.system(size: 10.5, weight: .regular))
            .foregroundStyle(LXPalette.textTertiary)
            .multilineTextAlignment(.center)
            .lineSpacing(3)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 4)
    }

    private var footerText: String {
        if source == .aggregate {
            return String(
                localized: "聚合榜来自已启用音源的公开搜索结果，按出现次数与排名加权排序，同一歌曲自动合并；日期哈希让当天排序保持稳定。"
            )
        }
        if currentBoard.usesAggregate {
            return String(
                localized: "\(source.title)暂未提供官方\(category.title)，当前展示聚合榜结果。"
            )
        }
        return String(
            localized: "榜单数据来自\(source.title)的公开接口，仅作展示；歌曲版权归各平台所有。"
        )
    }

    // MARK: - Actions

    private func selectSource(_ newValue: ChartSource) {
        guard source != newValue else { return }
        Haptic.selection()
        source = newValue
    }

    private func selectCategory(_ newValue: ChartCategory) {
        guard category != newValue else { return }
        Haptic.selection()
        category = newValue
    }

    private func load(force: Bool) async {
        await store.load(
            source: source,
            category: category,
            registry: registry,
            force: force
        )
    }

}

/// Playback actions observe `PlaybackController` here so the whole charts page
/// does not re-render when the player state changes.
private struct ChartPlayAllButton: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var player: PlaybackController

    let entries: [ChartEntry]

    var body: some View {
        Button {
            guard let first = entries.first else { return }
            Haptic.medium()
            player.play(first.track, in: entries.map(\.track))
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "play.fill")
                    .font(.system(size: 11, weight: .bold))
                Text("播放全部")
                    .font(LXFont.caption(12, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .background(Capsule().fill(settings.settings.accent.gradient))
        }
        .buttonStyle(PressableButtonStyle(scale: 0.97))
    }
}

private struct ChartRow: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var player: PlaybackController

    let entry: ChartEntry
    /// The full board is only needed when playback starts, so rows keep the
    /// entries and map them to tracks on tap instead of rebuilding the array on
    /// every list render.
    let entries: [ChartEntry]

    private var isActive: Bool {
        player.currentTrack?.identityKey == entry.track.identityKey
    }

    private var secondaryLine: String {
        let album = entry.track.album.lxTrimmed
        if album.isEmpty {
            return entry.track.artist
        }
        return "\(entry.track.artist) · \(album)"
    }

    var body: some View {
        Button {
            Haptic.light()
            player.play(
                entry.track,
                in: entries.isEmpty ? [entry.track] : entries.map(\.track)
            )
        } label: {
            HStack(spacing: 10) {
                Text("\(entry.rank)")
                    .font(LXFont.caption(13, weight: .bold))
                    .foregroundStyle(
                        entry.rank <= 3
                            ? settings.settings.accent.primary
                            : LXPalette.textTertiary
                    )
                    .monospacedDigit()
                    .frame(width: 24, alignment: .center)

                ArtworkView(track: entry.track, size: 52, shadow: false)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(entry.track.title)
                            .font(LXFont.body(15, weight: .semibold))
                            .foregroundStyle(
                                isActive
                                    ? settings.settings.accent.primary
                                    : LXPalette.textPrimary
                            )
                            .lineLimit(1)

                        if let badge = entry.badge, !badge.isEmpty {
                            CapsuleTag(
                                text: badge,
                                tint: settings.settings.accent.primary,
                                filled: false
                            )
                        }
                    }

                    Text(secondaryLine)
                        .font(LXFont.caption(12))
                        .foregroundStyle(LXPalette.textSecondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if isActive {
                    PlayingIndicator(isPlaying: player.isPlaying)
                        .frame(width: 26, alignment: .trailing)
                } else if let duration = entry.track.duration {
                    Text(duration.lxClock)
                        .font(LXFont.caption(11, weight: .medium))
                        .foregroundStyle(LXPalette.textTertiary)
                        .monospacedDigit()
                        .frame(width: 36, alignment: .trailing)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 7)
        .accessibilityLabel(
            String(
                localized: "\(entry.track.title)，\(entry.track.artist)，第 \(entry.rank) 名，点击播放"
            )
        )
    }
}

private struct ChartSkeletonView: View {
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool {
        systemReduceMotion || ProcessInfo.processInfo.arguments.contains("-uiTestsDisableAnimations")
    }
    @State private var pulse = false

    var body: some View {
        VStack(spacing: 16) {
            ForEach(0..<6, id: \.self) { index in
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(LXPalette.textTertiary.opacity(0.18))
                        .frame(width: 16, height: 12)
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(LXPalette.textTertiary.opacity(0.18))
                        .frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 8) {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(LXPalette.textTertiary.opacity(0.18))
                            .frame(width: CGFloat(120 + (index % 3) * 28), height: 12)
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(LXPalette.textTertiary.opacity(0.12))
                            .frame(width: CGFloat(82 + (index % 2) * 30), height: 10)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(16)
        .lxGlass(radius: 26, shadow: false)
        .opacity(pulse ? 0.55 : 0.95)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }
}
