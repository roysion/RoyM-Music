import SwiftUI
import Foundation

struct TrackPickerView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var search: SearchService

    let playlistID: String

    @State private var query = ""
    @State private var results: [Track] = []
    @State private var isSearching = false
    @State private var didSearch = false
    @State private var didLoadInitial = false
    @State private var searchTask: Task<Void, Never>?
    @State private var searchToken = UUID()
    @State private var failureCount = 0

    private let demo = DemoLibrary.shared

    private var playlistName: String {
        library.playlist(withID: playlistID)?.name ?? String(localized: "歌单")
    }

    var body: some View {
        let addedKeys = Set(
            library.playlist(withID: playlistID)?.tracks.map(\.identityKey) ?? []
        )
        return NavigationStack {
            ZStack {
                AuroraBackground()

                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("添加到「\(playlistName)」")
                            .font(LXFont.caption(12, weight: .medium))
                            .foregroundStyle(LXPalette.textSecondary)
                            .lineLimit(1)

                        SearchBar(
                            text: $query,
                            placeholder: "搜索要添加的歌曲",
                            autoFocus: true,
                            onSubmit: { scheduleSearch(query, debounce: 0) }
                        )
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 12)

                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(
                                    query.lxTrimmed.isEmpty
                                        ? (registry.isBuiltinSourceEnabled
                                            ? String(localized: "示例曲目")
                                            : String(localized: "歌曲"))
                                        : String(localized: "搜索结果")
                                )
                                    .font(LXFont.title(18))
                                    .foregroundStyle(LXPalette.textPrimary)
                                if !query.lxTrimmed.isEmpty && didSearch {
                                    Text("\(results.count) 首")
                                        .font(LXFont.caption(11, weight: .semibold))
                                        .foregroundStyle(LXPalette.textTertiary)
                                }
                                Spacer()
                                if isSearching {
                                    ProgressView()
                                        .tint(LXPalette.textSecondary)
                                        .scaleEffect(0.8)
                                }
                            }

                            if results.isEmpty {
                                emptyResults
                            } else {
                                LazyVStack(spacing: 0) {
                                    ForEach(Array(results.enumerated()), id: \.element.id) { index, track in
                                        pickerRow(track, isAdded: addedKeys.contains(track.identityKey))
                                        if index < results.count - 1 {
                                            Divider()
                                                .overlay(LXPalette.divider)
                                                .padding(.leading, 64)
                                        }
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .lxGlass(radius: 26)
                            }

                            if failureCount > 0 {
                                Text("\(failureCount) 个音源搜索失败，已展示其他音源的结果。")
                                    .font(LXFont.caption(11))
                                    .foregroundStyle(LXPalette.textTertiary)
                                    .frame(maxWidth: .infinity, alignment: .center)
                            }

                            Text("轻点歌曲即可加入或移出歌单。线上音源会自动合并重复歌曲，并保留备用音源。")
                                .font(LXFont.caption(11))
                                .foregroundStyle(LXPalette.textTertiary)
                                .lineSpacing(3)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.top, 2)
                        }
                        .padding(.horizontal, 20)
                        .padding(.bottom, 24)
                    }
                    .scrollIndicators(.hidden)
                    .scrollDismissesKeyboard(.interactively)
                }
            }
            .navigationTitle("添加歌曲")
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
            .task {
                if !didLoadInitial {
                    didLoadInitial = true
                    results = registry.isBuiltinSourceEnabled ? demo.tracks : []
                }
            }
            .onChange(of: query) { _, newValue in
                scheduleSearch(newValue, debounce: 0.35)
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private var emptyResults: some View {
        VStack(spacing: 12) {
            if isSearching {
                ProgressView()
                    .tint(LXPalette.textSecondary)
                Text("正在搜索「\(query.lxTrimmed)」…")
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
            } else {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(LXPalette.textTertiary)
                Text(
                    query.lxTrimmed.isEmpty
                        ? String(localized: "还没有可添加的歌曲")
                        : String(localized: "没有找到可添加的歌曲")
                )
                    .font(LXFont.title(18))
                    .foregroundStyle(LXPalette.textPrimary)
                Text(
                    query.lxTrimmed.isEmpty
                        ? String(localized: "添加音源后，这里会显示可添加的歌曲。")
                        : String(localized: "试试更短的关键词，或在「音源」中检查已启用的音源。")
                )
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 46)
        .padding(.horizontal, 24)
        .lxGlass(radius: 26, shadow: false)
    }

    private func pickerRow(_ track: Track, isAdded: Bool) -> some View {
        Button {
            Haptic.light()
            library.toggle(track, inPlaylist: playlistID)
        } label: {
            HStack(spacing: 12) {
                ArtworkView(track: track, size: 48, cornerRadius: 14, shadow: false)

                VStack(alignment: .leading, spacing: 4) {
                    Text(track.title)
                        .font(LXFont.body(14, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                        .lineLimit(1)
                    Text(subtitle(for: track))
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Image(systemName: isAdded ? "checkmark.circle.fill" : "plus.circle")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(isAdded ? settings.settings.accent.primary : LXPalette.textTertiary)
                    .contentTransition(.symbolEffect(.replace))
            }
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            isAdded
                ? String(localized: "已添加 \(track.title)，轻点移除")
                : String(localized: "添加 \(track.title)")
        )
    }

    private func subtitle(for track: Track) -> String {
        switch track.kind {
        case .remote:
            return "\(track.artist) · \(registry.displayName(for: track.sourceID))"
        case .demo:
            return String(localized: "\(track.artist) · 示例音源")
        case .local:
            return String(localized: "\(track.artist) · 本地音乐")
        case .downloaded:
            return String(localized: "\(track.artist) · 已下载")
        }
    }

    private func scheduleSearch(_ raw: String, debounce: TimeInterval) {
        searchTask?.cancel()
        let trimmed = raw.lxTrimmed

        guard !trimmed.isEmpty else {
            searchToken = UUID()
            isSearching = false
            didSearch = false
            failureCount = 0
            results = registry.isBuiltinSourceEnabled ? demo.tracks : []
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
            results = []
            failureCount = 0

            let outcome = await search.search(query: trimmed, limitPerSource: settings.settings.searchLimit)

            guard !Task.isCancelled, searchToken == token, query.lxTrimmed == trimmed else { return }
            results = outcome.tracks
            failureCount = outcome.failures.count
            isSearching = false
        }
    }
}
