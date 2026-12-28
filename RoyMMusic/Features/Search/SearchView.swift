import SwiftUI
import Foundation

struct SearchView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var player: PlaybackController
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var search: SearchService

    /// UI-test-only hook: replace the indeterminate search spinner with a
    /// static glyph so XCUITest can reach an idle state while results load.
    private var suppressIndeterminateProgress: Bool {
        ProcessInfo.processInfo.arguments.contains("-uiTestsDisableIndeterminateProgress")
    }

    @State private var query = ""
    @State private var results: [Track] = []
    @State private var failures: [SourceFailure] = []
    @State private var isSearching = false
    @State private var didSearch = false
    /// Bumped whenever `results` is replaced, so the filtering/grouping cache
    /// below only rebuilds when the result set actually changes. Typing in the
    /// search field changes only `query`, which must not re-filter or re-group
    /// every already-fetched result on each keystroke.
    @State private var resultsVersion = 0
    @State private var resultCache = SearchResultDerivationCache()
    @State private var elapsed: TimeInterval = 0
    @State private var searchedSourceCount = 0
    @State private var searchTask: Task<Void, Never>?
    @State private var searchToken = UUID()
    @State private var isFailuresExpanded = false
    @State private var filter = SearchFilter()
    @State private var grouping: SearchGrouping = .none
    @State private var showSaveFilter = false
    @State private var filterNameDraft = ""
    @State private var showSavedFilters = false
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
                guard newValue.lxTrimmed != (scheduledTerm ?? "") else { return }
                scheduleSearch(newValue, debounce: 0.35)
            }
            .onChange(of: registry.homeSourceSignature) { _, _ in
                guard !query.lxTrimmed.isEmpty else { return }
                // Source display names feed the source grouping; drop the
                // derived cache while the refreshed search is scheduled.
                resultsVersion &+= 1
                scheduleSearch(query, debounce: 0.25)
            }
            .alert("保存当前筛选", isPresented: $showSaveFilter) {
                TextField("筛选名称", text: $filterNameDraft)
                Button("取消", role: .cancel) {
                    filterNameDraft = ""
                }
                Button("保存") {
                    saveCurrentFilter()
                }
                .disabled(filterNameDraft.lxTrimmed.isEmpty)
            } message: {
                Text("保存当前的音源、音质、时长筛选和分组方式，之后可一键套用。")
            }
            .sheet(isPresented: $showSavedFilters) {
                SavedSearchFiltersView { saved in
                    applySavedFilter(saved)
                }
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
                // Scheduling the search from the binding setter (instead of
                // relying only on `onChange(of: query)`) keeps the debounce in
                // lockstep with every write the text field makes, including
                // IME / XCUITest input where a value can be visible before the
                // change notification arrives. `scheduledTerm` deduplicates
                // against the `onChange` fallback.
                text: Binding(
                    get: { query },
                    set: { updateQuery($0) }
                ),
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
        LazyVStack(alignment: .leading, spacing: 24) {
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
                                .background(Capsule().fill(LXPalette.card.opacity(0.72)))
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

            if !search.savedFilters.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("已保存筛选")
                            .font(LXFont.title(19))
                            .foregroundStyle(LXPalette.textPrimary)
                        Spacer()
                        Button("管理") {
                            Haptic.light()
                            showSavedFilters = true
                        }
                        .font(LXFont.caption(12, weight: .semibold))
                        .foregroundStyle(LXPalette.textSecondary)
                        .buttonStyle(.plain)
                        .accessibilityLabel("管理已保存的筛选")
                    }

                    FlowLayout(spacing: 8, lineSpacing: 8) {
                        ForEach(search.savedFilters) { saved in
                            Button {
                                applySavedFilter(saved)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "bookmark.fill")
                                        .font(.system(size: 10, weight: .semibold))
                                    Text(saved.name)
                                        .font(LXFont.caption(12, weight: .medium))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(LXPalette.textSecondary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Capsule().fill(LXPalette.card.opacity(0.72)))
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 0.8))
                            }
                            .buttonStyle(PressableButtonStyle(scale: 0.96))
                            .accessibilityLabel("应用筛选 \(saved.name)")
                            .contextMenu {
                                Button(role: .destructive) {
                                    search.deleteSavedFilter(id: saved.id)
                                } label: {
                                    Label("删除筛选", systemImage: "trash")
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
                                .background(Capsule().fill(LXPalette.card.opacity(0.72)))
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8))
                        }
                        .buttonStyle(PressableButtonStyle(scale: 0.96))
                    }
                }
            }

            sourceInfoCard

            Text(
                "提示：同时搜索全部已启用的线上音源\(registry.isBuiltinSourceEnabled ? String(localized: "与内置示例音源") : "")。同一首歌出现在多个音源时会自动合并，并在播放时自动切换备用源。"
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
                            ? (demoEnabled
                                ? String(localized: "当前仅内置示例音源可用")
                                : String(localized: "还没有可用音源"))
                            : (demoEnabled
                                ? String(localized: "\(online) 个线上音源 + 内置示例音源")
                                : String(localized: "\(online) 个线上音源"))
                    )
                        .font(LXFont.caption(12))
                        .foregroundStyle(LXPalette.textSecondary)
                }
                Spacer()
            }

            Divider().overlay(LXPalette.divider)

            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        online == 0
                            ? String(localized: "还没有启用音源")
                            : String(localized: "线路状态")
                    )
                        .font(LXFont.caption(12, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                    Text(
                        online == 0
                            ? String(localized: "添加 JSON 音源、导入洛雪 JS 音源或 MusicFree 插件后即可搜索完整曲库")
                            : routeSummary
                    )
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.textSecondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 4)
                Button {
                    Haptic.light()
                    app.selectedTab = .sources
                } label: {
                    Text(
                        online == 0
                            ? String(localized: "添加音源")
                            : String(localized: "管理")
                    )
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
        if registry.isTesting { return String(localized: "正在测速…") }
        guard summary.lineCount > 0 else { return String(localized: "点击管理音源与线路") }
        var text = String(localized: "\(summary.reachableCount)/\(summary.lineCount) 条线路可用")
        if let average = summary.averageLatencyMs {
            text += String(localized: " · 平均 \(average) ms")
        }
        return text
    }

    private var searchingContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                if suppressIndeterminateProgress {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(LXPalette.textSecondary)
                } else {
                    ProgressView()
                        .tint(LXPalette.textSecondary)
                }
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
        return LazyVStack(alignment: .leading, spacing: 16) {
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
            } else if grouping != .none, !groupedResults.isEmpty {
                groupedResultList

                Text(
                    "结果来自 \(totalSearchedSourceCount) 个音源\(registry.isBuiltinSourceEnabled ? String(localized: "（含内置示例音源）") : "")，已按「\(grouping.title)」分组。点击歌曲即可播放。"
                )
                    .font(LXFont.caption(11))
                    .foregroundStyle(LXPalette.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 2)
            } else {
                LazyVStack(spacing: 0) {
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
                    "结果来自 \(totalSearchedSourceCount) 个音源\(registry.isBuiltinSourceEnabled ? String(localized: "（含内置示例音源）") : "")，点击歌曲即可播放。"
                )
                    .font(LXFont.caption(11))
                    .foregroundStyle(LXPalette.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 2)
            }
        }
    }

    private var filteredResults: [Track] {
        derivation.filtered
    }

    private var groupedResults: [SearchResultGroup] {
        derivation.groups
    }

    /// Filtering, grouping and the source menu options are all derived from the
    /// same inputs. Resolve them through a cache keyed by the result version and
    /// the active filter/grouping so unrelated view updates (typing, toasts,
    /// playback state, saved-filter changes) reuse the previous arrays.
    private var derivation: SearchResultDerivation {
        resultCache.resolve(
            version: resultsVersion,
            results: results,
            filter: filter,
            grouping: grouping,
            sourceName: { registry.displayName(for: $0) }
        )
    }

    private var groupedResultList: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            ForEach(groupedResults) { group in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.title)
                                .font(LXFont.title(18))
                                .foregroundStyle(LXPalette.textPrimary)
                                .lineLimit(1)
                            Text(group.subtitle)
                                .font(LXFont.caption(11))
                                .foregroundStyle(LXPalette.textTertiary)
                        }
                        Spacer(minLength: 4)
                        Button {
                            Haptic.light()
                            guard let first = group.tracks.first else { return }
                            player.play(first, in: group.tracks)
                            app.openPlayer()
                        } label: {
                            Image(systemName: "play.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(settings.settings.accent.primary)
                                .frame(width: 32, height: 32)
                                .background(Circle().fill(LXPalette.card.opacity(0.72)))
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("播放\(group.title)的\(group.tracks.count)首歌曲")
                    }
                    .padding(.horizontal, 6)

                    LazyVStack(spacing: 0) {
                        ForEach(Array(group.tracks.enumerated()), id: \.element.id) { index, track in
                            TrackRow(track: track, context: group.tracks)
                            if index < group.tracks.count - 1 {
                                Divider()
                                    .overlay(LXPalette.divider)
                                    .padding(.leading, 74)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .lxGlass(radius: 26)
                }
            }
        }
    }

    private var availableSourceIDs: [String] {
        derivation.sourceIDs
    }

    /// Filters are applied locally to the result set already in memory; changing
    /// one never starts a network search.
    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Menu {
                    filterOptionButton(
                        String(localized: "全部音源"),
                        selected: filter.sourceID == nil
                    ) {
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

                Menu {
                    ForEach(SearchGrouping.allCases) { option in
                        filterOptionButton(option.title, selected: grouping == option) {
                            grouping = option
                        }
                    }
                } label: {
                    filterPill(
                        icon: "rectangle.3.group",
                        title: grouping == .none ? "分组" : grouping.title,
                        active: grouping != .none
                    )
                }
                .accessibilityLabel("结果分组方式")

                Menu {
                    if search.savedFilters.isEmpty {
                        Button("还没有保存的筛选") {}
                            .disabled(true)
                        Divider()
                    } else {
                        ForEach(search.savedFilters) { saved in
                            Button {
                                applySavedFilter(saved)
                            } label: {
                                Label(saved.name, systemImage: "bookmark")
                            }
                        }
                        Divider()
                    }
                    Button {
                        Haptic.light()
                        showSavedFilters = true
                    } label: {
                        Label("管理已保存筛选", systemImage: "bookmark.circle")
                    }
                } label: {
                    filterPill(
                        icon: "bookmark",
                        title: search.savedFilters.isEmpty
                            ? String(localized: "已保存")
                            : String(localized: "已保存 \(search.savedFilters.count)"),
                        active: false
                    )
                }
                .accessibilityLabel("已保存的搜索筛选")

                if filter.isActive || grouping != .none {
                    Button {
                        Haptic.light()
                        filterNameDraft = ""
                        showSaveFilter = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "bookmark.badge.plus")
                                .font(.system(size: 10, weight: .semibold))
                            Text("保存")
                                .font(LXFont.caption(12, weight: .semibold))
                        }
                        .foregroundStyle(LXPalette.textSecondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(LXPalette.card.opacity(0.72)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 0.8))
                    }
                    .buttonStyle(PressableButtonStyle(scale: 0.96))
                    .accessibilityLabel("保存当前筛选")
                }

                if filter.isActive || grouping != .none {
                    Button {
                        Haptic.light()
                        withAnimation(.easeInOut(duration: 0.2)) {
                            filter.reset()
                            grouping = .none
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
                        .background(Capsule().fill(LXPalette.card.opacity(0.72)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 0.8))
                    }
                    .buttonStyle(PressableButtonStyle(scale: 0.96))
                    .accessibilityLabel("重置筛选与分组")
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
            Text(AppLocalization.string(title))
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
                .fill(LXPalette.card.opacity(0.72))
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
            if results.isEmpty { return String(localized: "没有找到歌曲") }
            if visible.isEmpty { return String(localized: "没有符合筛选的歌曲") }
            if filter.isActive { return String(localized: "筛选后 \(visible.count) 首歌曲") }
            return String(localized: "找到 \(results.count) 首歌曲")
        }()
        return HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(LXFont.title(20))
                    .foregroundStyle(LXPalette.textPrimary)
                    .accessibilityIdentifier("search-result-summary")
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
                        .background(Capsule().fill(LXPalette.card.opacity(0.72)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var resultsSubtitle: String {
        var text = String(
            localized: "耗时 \(Int(elapsed * 1000)) ms · 已搜索 \(totalSearchedSourceCount) 个音源"
        )
        if filter.isActive, !results.isEmpty {
            text += String(localized: " · 已筛选 \(filter.activeCount) 项")
        }
        if grouping != .none, !results.isEmpty {
            text += String(localized: " · 分组：\(grouping.title)")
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
                LazyVStack(alignment: .leading, spacing: 9) {
                    ForEach(failures) { failure in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(failure.sourceName)
                                .font(LXFont.caption(12, weight: .semibold))
                                .foregroundStyle(LXPalette.textPrimary)
                            Text(AppLocalization.string(failure.message))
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
                message: String(
                    localized: "「\(query.lxTrimmed)」没有结果。添加 JSON 音源、导入洛雪 JS 自定义源或 MusicFree 插件后，可以搜索更完整的曲库。"
                ),
                actionTitle: "去添加音源",
                action: { app.selectedTab = .sources }
            )
        } else if online == 0 {
            EmptyStateView(
                icon: "music.note.list",
                title: "示例音源中没有结果",
                message: String(
                    localized: "「\(query.lxTrimmed)」在内置示例音源中没有结果。添加 JSON 音源、导入洛雪 JS 自定义源或 MusicFree 插件后，可以搜索更完整的曲库。"
                ),
                actionTitle: "去添加音源",
                action: { app.selectedTab = .sources }
            )
        } else if !failures.isEmpty {
            EmptyStateView(
                icon: "wifi.slash",
                title: "音源暂时不可用",
                message: String(
                    localized: "「\(query.lxTrimmed)」没有结果，部分音源搜索失败。展开上方失败详情，检查线路、接口配置或 JS 脚本状态后重试。"
                ),
                actionTitle: "重新搜索",
                action: { scheduleSearch(query, debounce: 0) }
            )
        } else {
            EmptyStateView(
                icon: "magnifyingglass",
                title: String(localized: "没有找到「\(query.lxTrimmed)」"),
                message: String(
                    localized: "试试更短的关键词、歌手名，或检查已启用的音源与自定义脚本。\(demoEnabled ? String(localized: "内置示例音源也参与了本次搜索。") : "")"
                ),
                actionTitle: "再搜一次",
                action: { scheduleSearch(query, debounce: 0) }
            )
        }
    }

    private var filteredEmptyResults: some View {
        EmptyStateView(
            icon: "line.3.horizontal.decrease.circle",
            title: "没有符合筛选的歌曲",
            message: String(
                localized: "当前找到的 \(results.count) 首歌曲都不符合所选条件。可以放宽音质或时长，切换音源，或者重置筛选查看全部结果。"
            ),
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

    /// Applies a text-field edit and schedules the debounced search for it.
    private func updateQuery(_ newValue: String) {
        guard newValue != query else { return }
        query = newValue
        guard newValue.lxTrimmed != scheduledTerm else { return }
        scheduleSearch(newValue, debounce: 0.35)
    }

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
            resultsVersion &+= 1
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

            let outcome = await search.search(query: trimmed, limitPerSource: settings.settings.searchLimit)

            guard !Task.isCancelled, searchToken == token, query.lxTrimmed == trimmed else { return }
            results = outcome.tracks
            resultsVersion &+= 1
            failures = outcome.failures
            elapsed = outcome.elapsed
            searchedSourceCount = outcome.onlineSourceCount
            isSearching = false
            search.remember(trimmed)
        }
    }

    // MARK: - Saved filters

    private func saveCurrentFilter() {
        guard let saved = search.saveFilter(
            named: filterNameDraft,
            filter: filter,
            grouping: grouping
        ) else {
            app.showToast(
                String(localized: "请输入筛选名称"),
                icon: "exclamationmark.triangle.fill"
            )
            return
        }
        Haptic.success()
        app.showToast(
            String(localized: "已保存筛选「\(saved.name)」"),
            icon: "bookmark.fill"
        )
        filterNameDraft = ""
    }

    private func applySavedFilter(_ saved: SavedSearchFilter) {
        Haptic.selection()
        withAnimation(.easeInOut(duration: 0.2)) {
            filter = saved.filter
            grouping = saved.grouping
        }
        app.showToast(
            String(localized: "已应用筛选「\(saved.name)」"),
            icon: "bookmark.fill"
        )
    }
}

private struct SearchResultGroup: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let tracks: [Track]
}

private struct SearchResultDerivation {
    let filtered: [Track]
    let groups: [SearchResultGroup]
    let sourceIDs: [String]
}

private struct SearchResultCacheKey: Equatable {
    let version: Int
    let filter: SearchFilter
    let grouping: SearchGrouping
}

/// Memoizes the pure filter/group/source derivation. The cache is intentionally
/// not an `ObservableObject`: resolving it only mutates view-local memo state
/// and never publishes an update of its own.
private final class SearchResultDerivationCache {
    private var key: SearchResultCacheKey?
    private var cached = SearchResultDerivation(filtered: [], groups: [], sourceIDs: [])

    func resolve(
        version: Int,
        results: [Track],
        filter: SearchFilter,
        grouping: SearchGrouping,
        sourceName: (String) -> String
    ) -> SearchResultDerivation {
        let newKey = SearchResultCacheKey(
            version: version,
            filter: filter,
            grouping: grouping
        )
        if key == newKey { return cached }

        let value = Self.derive(
            results: results,
            filter: filter,
            grouping: grouping,
            sourceName: sourceName
        )
        key = newKey
        cached = value
        return value
    }

    private static func derive(
        results: [Track],
        filter: SearchFilter,
        grouping: SearchGrouping,
        sourceName: (String) -> String
    ) -> SearchResultDerivation {
        let filtered = filter.isActive ? results.filter { filter.matches($0) } : results

        var sourceIDs: [String] = []
        var seen = Set<String>()
        for track in results {
            for sourceID in track.searchableSourceIDs where seen.insert(sourceID).inserted {
                sourceIDs.append(sourceID)
            }
        }

        guard grouping != .none else {
            return SearchResultDerivation(
                filtered: filtered,
                groups: [],
                sourceIDs: sourceIDs
            )
        }

        var order: [String] = []
        var buckets: [String: [Track]] = [:]
        for track in filtered {
            let key: String
            switch grouping {
            case .none:
                continue
            case .artist:
                let artist = track.artist.lxTrimmed
                key = "artist::" + (artist.isEmpty ? "未知歌手" : artist.lxFolded)
            case .album:
                key = "album::" + track.displayAlbum.lxFolded
            case .source:
                key = "source::" + sourceGroupTitle(for: track, sourceName: sourceName).lxFolded
            }
            if buckets[key] == nil {
                order.append(key)
                buckets[key] = []
            }
            buckets[key]?.append(track)
        }

        let groups: [SearchResultGroup] = order.compactMap { key in
            guard let tracks = buckets[key], let first = tracks.first else { return nil }
            switch grouping {
            case .none:
                return nil
            case .artist:
                let title = first.artist.lxTrimmed.isEmpty
                    ? String(localized: "未知歌手")
                    : first.artist.lxTrimmed
                return SearchResultGroup(
                    id: key,
                    title: title,
                    subtitle: String(localized: "\(tracks.count) 首歌曲"),
                    tracks: tracks
                )
            case .album:
                let artist = first.artist.lxTrimmed.isEmpty
                    ? String(localized: "未知歌手")
                    : first.artist.lxTrimmed
                return SearchResultGroup(
                    id: key,
                    title: first.displayAlbum,
                    subtitle: String(localized: "\(artist) · \(tracks.count) 首歌曲"),
                    tracks: tracks
                )
            case .source:
                return SearchResultGroup(
                    id: key,
                    title: sourceGroupTitle(for: first, sourceName: sourceName),
                    subtitle: String(localized: "\(tracks.count) 首歌曲"),
                    tracks: tracks
                )
            }
        }

        return SearchResultDerivation(
            filtered: filtered,
            groups: groups,
            sourceIDs: sourceIDs
        )
    }

    private static func sourceGroupTitle(
        for track: Track,
        sourceName: (String) -> String
    ) -> String {
        switch track.kind {
        case .demo:
            return String(localized: "内置示例音源")
        case .local:
            return String(localized: "本地音乐")
        case .downloaded:
            return String(localized: "已下载")
        case .remote:
            if let sourceID = track.sourceID, !sourceID.isEmpty {
                return sourceName(sourceID)
            }
            if let sourceID = track.searchableSourceIDs.first {
                return sourceName(sourceID)
            }
            return String(localized: "未知音源")
        }
    }
}

private struct SavedSearchFiltersView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var search: SearchService
    @EnvironmentObject private var settings: SettingsStore

    let onApply: (SavedSearchFilter) -> Void

    @State private var pendingDeletion: SavedSearchFilter?

    init(onApply: @escaping (SavedSearchFilter) -> Void) {
        self.onApply = onApply
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()

                ScrollView {
                    if search.savedFilters.isEmpty {
                        EmptyStateView(
                            icon: "bookmark",
                            title: "还没有保存的筛选",
                            message: "在搜索结果上方设置音源、音质、时长或分组后，点击「保存」就能在这里一键套用。"
                        )
                        .padding(.top, 60)
                        .padding(.horizontal, 20)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(search.savedFilters) { saved in
                                savedRow(saved)
                            }

                            Text("筛选保存在这台设备上，只记录筛选条件与分组方式，不会保存搜索关键词。")
                                .font(LXFont.caption(11))
                                .foregroundStyle(LXPalette.textTertiary)
                                .lineSpacing(3)
                                .padding(.horizontal, 4)
                                .padding(.top, 2)
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 8)
                        .padding(.bottom, 26)
                    }
                }
                .scrollIndicators(.hidden)
            }
            .navigationTitle("已保存的筛选")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                    .font(LXFont.body(15, weight: .semibold))
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(32)
        .confirmationDialog(
            "删除已保存的筛选？",
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let saved = pendingDeletion {
                    Haptic.light()
                    search.deleteSavedFilter(id: saved.id)
                }
                pendingDeletion = nil
            }
            Button("取消", role: .cancel) {
                pendingDeletion = nil
            }
        } message: {
            if let pendingDeletion {
                Text("将删除筛选「\(pendingDeletion.name)」。")
            }
        }
    }

    private func savedRow(_ saved: SavedSearchFilter) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(saved.name)
                    .font(LXFont.body(15, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)
                    .lineLimit(1)
                Text(saved.summary)
                    .font(LXFont.caption(11))
                    .foregroundStyle(LXPalette.textSecondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)

            Button {
                Haptic.selection()
                onApply(saved)
                dismiss()
            } label: {
                Text("应用")
                    .font(LXFont.caption(12, weight: .semibold))
                    .foregroundStyle(settings.settings.accent.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(settings.settings.accent.primary.opacity(0.14)))
                    .overlay(Capsule().strokeBorder(settings.settings.accent.primary.opacity(0.28), lineWidth: 0.8))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("应用筛选 \(saved.name)")

            Button(role: .destructive) {
                pendingDeletion = saved
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(LXPalette.danger)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("删除筛选 \(saved.name)")
        }
        .padding(14)
        .lxGlass(radius: 20)
    }
}

private struct SearchSkeletonView: View {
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
        .lxDecorativePulse()
    }
}
