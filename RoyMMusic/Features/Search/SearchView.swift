import SwiftUI
import Foundation

struct SearchView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var player: PlaybackController
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var search: SearchService

    @State private var query = ""
    @State private var results: [Track] = []
    @State private var failures: [SourceFailure] = []
    @State private var isSearching = false
    @State private var didSearch = false
    @State private var elapsed: TimeInterval = 0
    @State private var searchedSourceCount = 0
    @State private var searchTask: Task<Void, Never>?
    @State private var searchToken = UUID()
    @State private var isFailuresExpanded = false
    @State private var filter = SearchFilter()
    @State private var keyboardDismissToken = 0
    /// The trimmed term that has already been scheduled for the current text
    /// change. This lets hot-keyword chips start a search immediately without the
    /// debounced `onChange` handler scheduling the same term a second time.
    @State private var scheduledTerm: String?

    private var totalSearchedSourceCount: Int {
        searchedSourceCount + (registry.isBuiltinSourceEnabled ? 1 : 0)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 14)

                ScrollView {
                    content
                        .padding(.horizontal, 20)
                        .padding(.top, 4)
                        .padding(.bottom, 24)
                }
                .scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.immediately)
                .simultaneousGesture(
                    TapGesture().onEnded {
                        keyboardDismissToken &+= 1
                    }
                )
                .background(Color.clear)
            }
            .background(Color.clear)
            .toolbar(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") {
                        keyboardDismissToken &+= 1
                    }
                }
            }
            .onChange(of: query) { _, newValue in
                guard newValue.lxTrimmed != scheduledTerm else { return }
                scheduleSearch(newValue, debounce: 0.35)
            }
            .onChange(of: registry.homeSourceSignature) { _, _ in
                guard !query.lxTrimmed.isEmpty else { return }
                scheduleSearch(query, debounce: 0.25)
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("搜索")
                        .font(LXFont.display(30))
                        .foregroundStyle(LXPalette.textPrimary)
                    Text("聚合全部已启用音源，自动合并重复歌曲")
                        .font(LXFont.caption(12))
                        .foregroundStyle(LXPalette.textSecondary)
                }
                Spacer()
                if !query.isEmpty {
                    Text("\(filteredResults.count) 首")
                        .font(LXFont.caption(12, weight: .semibold))
                        .foregroundStyle(LXPalette.textTertiary)
                        .opacity(didSearch && !isSearching ? 1 : 0)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                keyboardDismissToken &+= 1
            }

            SearchBar(
                text: $query,
                placeholder: "搜索歌曲、歌手、专辑",
                autoFocus: app.selectedTab == .search,
                dismissFocus: keyboardDismissToken,
                onSubmit: {
                    keyboardDismissToken &+= 1
                    scheduleSearch(query, debounce: 0)
                }
            )
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if query.lxTrimmed.isEmpty {
            discoveryContent
        } else if isSearching {
            searchingContent
        } else if didSearch {
            resultsContent
        } else {
            discoveryContent
        }
    }

    private var discoveryContent: some View {
        VStack(alignment: .leading, spacing: 24) {
            if !search.recentQueries.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("最近搜索")
                            .font(LXFont.title(19))
                            .foregroundStyle(LXPalette.textPrimary)
                        Spacer()
                        Button("清空") {
                            Haptic.light()
                            search.clearRecent()
                        }
                        .font(LXFont.caption(12, weight: .semibold))
                        .foregroundStyle(LXPalette.textSecondary)
                        .buttonStyle(.plain)
                    }

                    FlowLayout(spacing: 8, lineSpacing: 8) {
                        ForEach(search.recentQueries, id: \.self) { term in
                            Button {
                                runQuery(term)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "clock")
                                        .font(.system(size: 10, weight: .semibold))
                                    Text(term)
                                        .font(LXFont.caption(12, weight: .medium))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(LXPalette.textSecondary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Capsule().fill(.ultraThinMaterial))
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 0.8))
                            }
                            .buttonStyle(PressableButtonStyle(scale: 0.96))
                            .contextMenu {
                                Button(role: .destructive) {
                                    search.removeRecent(term)
                                } label: {
                                    Label("移除这条记录", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 6) {
                    Image(systemName: "flame.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(LXPalette.warning)
                    Text("热门搜索")
                        .font(LXFont.title(19))
                        .foregroundStyle(LXPalette.textPrimary)
                }

                FlowLayout(spacing: 8, lineSpacing: 8) {
                    ForEach(SearchService.hotQueries, id: \.self) { term in
                        Button {
                            runQuery(term)
                        } label: {
                            Text(term)
                                .font(LXFont.caption(12, weight: .semibold))
                                .foregroundStyle(LXPalette.textPrimary)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                                .background(Capsule().fill(.ultraThinMaterial))
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8))
                        }
                        .buttonStyle(PressableButtonStyle(scale: 0.96))
                    }
                }
            }

            sourceInfoCard

            Text(
                "提示：同时搜索全部已启用的线上音源\(registry.isBuiltinSourceEnabled ? "与内置示例音源" : "")。同一首歌出现在多个音源时会自动合并，并在播放时自动切换备用源。"
            )
                .font(LXFont.caption(11))
                .foregroundStyle(LXPalette.textTertiary)
                .lineSpacing(4)
        }
    }

    private var sourceInfoCard: some View {
        let online = registry.onlineSourceCount
        let demoEnabled = registry.isBuiltinSourceEnabled
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                SourceIcon(symbol: "dot.radiowaves.left.and.right", tint: settings.settings.accent.primary, size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text("跨音源搜索")
                        .font(LXFont.body(15, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                    Text(
                        online == 0
                            ? (demoEnabled ? "当前仅内置示例音源可用" : "还没有可用音源")
                            : (demoEnabled ? "\(online) 个线上音源 + 内置示例音源" : "\(online) 个线上音源")
                    )
                        .font(LXFont.caption(12))
                        .foregroundStyle(LXPalette.textSecondary)
                }
                Spacer()
            }

            Divider().overlay(LXPalette.divider)

            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(online == 0 ? "还没有启用音源" : "线路状态")
                        .font(LXFont.caption(12, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                    Text(online == 0 ? "添加 JSON 音源或导入洛雪 JS 音源后即可搜索完整曲库" : routeSummary)
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.textSecondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 4)
                Button {
                    Haptic.light()
                    app.selectedTab = .sources
                } label: {
                    Text(online == 0 ? "添加音源" : "管理")
                        .font(LXFont.caption(12, weight: .semibold))
                        .foregroundStyle(settings.settings.accent.primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(settings.settings.accent.primary.opacity(0.14)))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .lxGlass(radius: 24)
    }

    private var routeSummary: String {
        let summary = registry.healthSummary
        if registry.isTesting { return "正在测速…" }
        guard summary.lineCount > 0 else { return "点击管理音源与线路" }
        var text = "\(summary.reachableCount)/\(summary.lineCount) 条线路可用"
        if let average = summary.averageLatencyMs {
            text += " · 平均 \(average) ms"
        }
        return text
    }

    private var searchingContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                ProgressView()
                    .tint(LXPalette.textSecondary)
                Text("正在搜索「\(query.lxTrimmed)」")
                    .font(LXFont.body(14, weight: .medium))
                    .foregroundStyle(LXPalette.textSecondary)
                    .lineLimit(1)
            }
            SearchSkeletonView()
        }
    }

    private var resultsContent: some View {
        let visible = filteredResults
        return VStack(alignment: .leading, spacing: 16) {
            resultsSummary

            if !results.isEmpty {
                filterBar
            }

            if !failures.isEmpty {
                failureNotice
            }

            if results.isEmpty {
                emptyResults
            } else if visible.isEmpty {
                filteredEmptyResults
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(visible.enumerated()), id: \.element.id) { index, track in
                        TrackRow(track: track, context: visible)
                        if index < visible.count - 1 {
                            Divider()
                                .overlay(LXPalette.divider)
                                .padding(.leading, 74)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .lxGlass(radius: 26)

                Text(
                    "结果来自 \(totalSearchedSourceCount) 个音源\(registry.isBuiltinSourceEnabled ? "（含内置示例音源）" : "")，点击歌曲即可播放。"
                )
                    .font(LXFont.caption(11))
                    .foregroundStyle(LXPalette.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 2)
            }
        }
    }

    private var filteredResults: [Track] {
        filter.isActive ? results.filter { filter.matches($0) } : results
    }

    private var availableSourceIDs: [String] {
        var seen = Set<String>()
        var ids: [String] = []
        for track in results {
            for sourceID in track.searchableSourceIDs where seen.insert(sourceID).inserted {
                ids.append(sourceID)
            }
        }
        return ids
    }

    /// Filters are applied locally to the result set already in memory; changing
    /// one never starts a network search.
    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Menu {
                    filterOptionButton("全部音源", selected: filter.sourceID == nil) {
                        filter.sourceID = nil
                    }
                    Divider()
                    ForEach(availableSourceIDs, id: \.self) { sourceID in
                        filterOptionButton(
                            registry.displayName(for: sourceID),
                            selected: filter.sourceID == sourceID
                        ) {
                            filter.sourceID = sourceID
                        }
                    }
                } label: {
                    filterPill(
                        icon: "dot.radiowaves.left.and.right",
                        title: filter.sourceID.map { registry.displayName(for: $0) } ?? "音源",
                        active: filter.sourceID != nil
                    )
                }

                Menu {
                    ForEach(SearchQualityFilter.allCases) { option in
                        filterOptionButton(option.title, selected: filter.quality == option) {
                            filter.quality = option
                        }
                    }
                } label: {
                    filterPill(
                        icon: "waveform",
                        title: filter.quality == .any ? "音质" : filter.quality.title,
                        active: filter.quality != .any
                    )
                }

                Menu {
                    ForEach(SearchDurationFilter.allCases) { option in
                        filterOptionButton(option.title, selected: filter.duration == option) {
                            filter.duration = option
                        }
                    }
                } label: {
                    filterPill(
                        icon: "clock",
                        title: filter.duration == .any ? "时长" : filter.duration.title,
                        active: filter.duration != .any
                    )
                }

                if filter.isActive {
                    Button {
                        Haptic.light()
                        withAnimation(.easeInOut(duration: 0.2)) {
                            filter.reset()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                            Text("重置")
                                .font(LXFont.caption(12, weight: .semibold))
                        }
                        .foregroundStyle(LXPalette.textSecondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(.ultraThinMaterial))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 0.8))
                    }
                    .buttonStyle(PressableButtonStyle(scale: 0.96))
                    .accessibilityLabel("重置筛选")
                }
            }
            .padding(.vertical, 1)
        }
        .scrollClipDisabled()
    }

    private func filterPill(icon: String, title: String, active: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
            Text(title)
                .font(LXFont.caption(12, weight: .semibold))
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .bold))
                .opacity(0.7)
        }
        .foregroundStyle(active ? settings.settings.accent.primary : LXPalette.textSecondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background {
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay {
                    Capsule().fill(
                        active
                            ? settings.settings.accent.primary.opacity(0.14)
                            : LXPalette.card.opacity(0.18)
                    )
                }
        }
        .overlay {
            Capsule().strokeBorder(
                active
                    ? settings.settings.accent.primary.opacity(0.32)
                    : Color.white.opacity(0.15),
                lineWidth: 0.8
            )
        }
    }

    @ViewBuilder
    private func filterOptionButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            Haptic.selection()
            action()
        } label: {
            if selected {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    private var resultsSummary: some View {
        let visible = filteredResults
        let title: String = {
            if results.isEmpty { return "没有找到歌曲" }
            if visible.isEmpty { return "没有符合筛选的歌曲" }
            if filter.isActive { return "筛选后 \(visible.count) 首歌曲" }
            return "找到 \(results.count) 首歌曲"
        }()
        return HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(LXFont.title(20))
                    .foregroundStyle(LXPalette.textPrimary)
                Text(resultsSubtitle)
                    .font(LXFont.caption(11))
                    .foregroundStyle(LXPalette.textTertiary)
            }
            Spacer()
            if !visible.isEmpty {
                Button {
                    Haptic.light()
                    if let first = visible.first {
                        player.play(first, in: visible)
                    }
                    app.openPlayer()
                } label: {
                    Label("播放全部", systemImage: "play.fill")
                        .font(LXFont.caption(12, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(.ultraThinMaterial))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var resultsSubtitle: String {
        var text = "耗时 \(Int(elapsed * 1000)) ms · 已搜索 \(totalSearchedSourceCount) 个音源"
        if filter.isActive, !results.isEmpty {
            text += " · 已筛选 \(filter.activeCount) 项"
        }
        return text
    }

    private var failureNotice: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.22)) {
                    isFailuresExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(LXPalette.warning)
                    Text("\(failures.count) 个音源搜索失败")
                        .font(LXFont.caption(12, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                    Spacer()
                    Image(systemName: isFailuresExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(LXPalette.textTertiary)
                }
            }
            .buttonStyle(.plain)

            if isFailuresExpanded {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(failures) { failure in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(failure.sourceName)
                                .font(LXFont.caption(12, weight: .semibold))
                                .foregroundStyle(LXPalette.textPrimary)
                            Text(failure.message)
                                .font(LXFont.caption(11))
                                .foregroundStyle(LXPalette.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .transition(.opacity)
            }
        }
        .padding(14)
        .background {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(LXPalette.warning.opacity(0.10))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(LXPalette.warning.opacity(0.24), lineWidth: 0.8)
        }
    }

    @ViewBuilder
    private var emptyResults: some View {
        let online = registry.onlineSourceCount
        let demoEnabled = registry.isBuiltinSourceEnabled
        if online == 0, !demoEnabled {
            EmptyStateView(
                icon: "antenna.radiowaves.left.and.right",
                title: "还没有可用音源",
                message: "「\(query.lxTrimmed)」没有结果。添加 JSON 音源，或导入洛雪 JS 自定义源后，可以搜索更完整的曲库。",
                actionTitle: "去添加音源",
                action: { app.selectedTab = .sources }
            )
        } else if online == 0 {
            EmptyStateView(
                icon: "music.note.list",
                title: "示例音源中没有结果",
                message: "「\(query.lxTrimmed)」在内置示例音源中没有结果。添加 JSON 音源或导入洛雪 JS 自定义源后，可以搜索更完整的曲库。",
                actionTitle: "去添加音源",
                action: { app.selectedTab = .sources }
            )
        } else if !failures.isEmpty {
            EmptyStateView(
                icon: "wifi.slash",
                title: "音源暂时不可用",
                message: "「\(query.lxTrimmed)」没有结果，部分音源搜索失败。展开上方失败详情，检查线路、接口配置或 JS 脚本状态后重试。",
                actionTitle: "重新搜索",
                action: { scheduleSearch(query, debounce: 0) }
            )
        } else {
            EmptyStateView(
                icon: "magnifyingglass",
                title: "没有找到「\(query.lxTrimmed)」",
                message: "试试更短的关键词、歌手名，或检查已启用的音源与自定义脚本。\(demoEnabled ? "内置示例音源也参与了本次搜索。" : "")",
                actionTitle: "再搜一次",
                action: { scheduleSearch(query, debounce: 0) }
            )
        }
    }

    private var filteredEmptyResults: some View {
        EmptyStateView(
            icon: "line.3.horizontal.decrease.circle",
            title: "没有符合筛选的歌曲",
            message: "当前找到的 \(results.count) 首歌曲都不符合所选条件。可以放宽音质或时长，切换音源，或者重置筛选查看全部结果。",
            actionTitle: "重置筛选",
            action: {
                Haptic.light()
                withAnimation(.easeInOut(duration: 0.2)) {
                    filter.reset()
                }
            }
        )
    }

    // MARK: - Search execution

    /// Fills the search bar and runs immediately. `scheduledTerm` lets the
    /// debounced `onChange` handler skip the duplicate scheduling pass.
    private func runQuery(_ raw: String) {
        let trimmed = raw.lxTrimmed
        guard !trimmed.isEmpty else { return }
        Haptic.light()
        keyboardDismissToken &+= 1
        query = trimmed
        scheduleSearch(trimmed, debounce: 0)
    }

    private func scheduleSearch(_ raw: String, debounce: TimeInterval) {
        searchTask?.cancel()
        let trimmed = raw.lxTrimmed
        scheduledTerm = trimmed.isEmpty ? nil : trimmed

        guard !trimmed.isEmpty else {
            searchToken = UUID()
            isSearching = false
            didSearch = false
            results = []
            failures = []
            elapsed = 0
            searchedSourceCount = 0
            filter.reset()
            return
        }

        let token = UUID()
        searchToken = token

        searchTask = Task { @MainActor in
            if debounce > 0 {
                try? await Task.sleep(nanoseconds: UInt64(debounce * 1_000_000_000))
                guard !Task.isCancelled else { return }
            }
            guard query.lxTrimmed == trimmed, searchToken == token else { return }

            isSearching = true
            didSearch = true
            isFailuresExpanded = false
            filter.reset()

            let outcome = await search.search(query: trimmed)

            guard !Task.isCancelled, searchToken == token, query.lxTrimmed == trimmed else { return }
            results = outcome.tracks
            failures = outcome.failures
            elapsed = outcome.elapsed
            searchedSourceCount = outcome.onlineSourceCount
            isSearching = false
            search.remember(trimmed)
        }
    }
}

private struct SearchSkeletonView: View {
    @State private var pulse = false

    var body: some View {
        VStack(spacing: 18) {
            ForEach(0..<6, id: \.self) { index in
                HStack(spacing: 12) {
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
                    Spacer()
                }
            }
        }
        .padding(16)
        .lxGlass(radius: 26, shadow: false)
        .opacity(pulse ? 0.55 : 0.95)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }
}
