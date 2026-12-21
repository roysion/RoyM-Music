import SwiftUI

struct LibraryView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var player: PlaybackController
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager

    @State private var showNewPlaylist = false
    @State private var newPlaylistName = ""
    @State private var pendingDeletion: Playlist?
    @State private var showClearHistory = false
    @State private var showClearDownloads = false

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 14)

                PillSegmentedControl(
                    options: LibraryTab.allCases,
                    selection: $app.libraryTab,
                    title: { $0.title }
                )
                .padding(.horizontal, 20)
                .padding(.bottom, 14)

                ScrollView {
                    content
                        .padding(.horizontal, 20)
                        .padding(.bottom, 24)
                }
                .scrollIndicators(.hidden)
                .background(Color.clear)
            }
            .background(Color.clear)
            .toolbar(.hidden, for: .navigationBar)
            .alert("新建歌单", isPresented: $showNewPlaylist) {
                TextField("歌单名称", text: $newPlaylistName)
                Button("取消", role: .cancel) {
                    newPlaylistName = ""
                }
                Button("创建") {
                    createPlaylist()
                }
                .disabled(newPlaylistName.lxTrimmed.isEmpty)
            } message: {
                Text("为歌单起个名字，之后可以随时添加歌曲。")
            }
            .confirmationDialog(
                "删除歌单？",
                isPresented: Binding(
                    get: { pendingDeletion != nil },
                    set: { if !$0 { pendingDeletion = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("删除", role: .destructive) {
                    if let playlist = pendingDeletion {
                        library.deletePlaylist(id: playlist.id)
                        app.showToast("已删除歌单「\(playlist.name)」", icon: "trash")
                    }
                    pendingDeletion = nil
                }
                Button("取消", role: .cancel) {
                    pendingDeletion = nil
                }
            } message: {
                if let playlist = pendingDeletion {
                    Text("将删除歌单「\(playlist.name)」，歌曲本身不会被删除。")
                }
            }
            .confirmationDialog(
                "清空播放记录？",
                isPresented: $showClearHistory,
                titleVisibility: .visible
            ) {
                Button("清空", role: .destructive) {
                    library.clearHistory()
                    app.showToast("已清空播放记录", icon: "clock.arrow.circlepath")
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("只会清空「最近播放」列表，不影响收藏与歌单。")
            }
            .confirmationDialog(
                "清空全部下载？",
                isPresented: $showClearDownloads,
                titleVisibility: .visible
            ) {
                Button("清空", role: .destructive) {
                    downloads.clearAll()
                    app.showToast("已清空全部下载", icon: "trash")
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将删除所有离线音频文件，歌单和收藏不受影响。")
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("音乐库")
                    .font(LXFont.display(30))
                    .foregroundStyle(LXPalette.textPrimary)
                Text(headerSubtitle)
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            NavigationLink {
                LocalMusicView()
            } label: {
                headerIcon("folder")
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel("本地音乐")

            LXIconButton(systemName: "plus", size: 40) {
                showNewPlaylist = true
            }
            .accessibilityLabel("新建歌单")
        }
    }

    private var headerSubtitle: String {
        switch app.libraryTab {
        case .playlists:
            return "\(library.playlists.count) 个歌单 · \(library.localTracks.count) 首本地音乐"
        case .favorites:
            return "\(library.favorites.count) 首喜欢的歌曲"
        case .recent:
            return "\(library.history.count) 条播放记录"
        case .downloads:
            return "\(downloads.items.count) 首 · \(downloads.totalBytes.lxByteCount)"
        }
    }

    private func headerIcon(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(LXPalette.textPrimary)
            .frame(width: 40, height: 40)
            .background(Circle().fill(.ultraThinMaterial))
            .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8))
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch app.libraryTab {
        case .playlists:
            playlistsContent
        case .favorites:
            favoritesContent
        case .recent:
            recentContent
        case .downloads:
            downloadsContent
        }
    }

    private var playlistsContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            NavigationLink {
                LocalMusicView()
            } label: {
                HStack(spacing: 14) {
                    SourceIcon(symbol: "folder.fill", tint: Color(hex: "#38BDF8"), size: 44)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("本地音乐")
                            .font(LXFont.body(15, weight: .semibold))
                            .foregroundStyle(LXPalette.textPrimary)
                        Text("\(library.localTracks.count) 首 · 从「文件」导入音频")
                            .font(LXFont.caption(12))
                            .foregroundStyle(LXPalette.textSecondary)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(LXPalette.textTertiary)
                }
                .padding(16)
                .lxGlass(radius: 24)
            }
            .buttonStyle(PressableButtonStyle(scale: 0.99))

            if library.playlists.isEmpty {
                EmptyStateView(
                    icon: "music.note.list",
                    title: "还没有歌单",
                    message: "把喜欢的歌曲整理成歌单，按心情、场景或专辑收藏。",
                    actionTitle: "新建歌单",
                    action: { showNewPlaylist = true }
                )
            } else {
                LazyVGrid(columns: columns, spacing: 20) {
                    ForEach(library.playlists) { playlist in
                        NavigationLink {
                            PlaylistDetailView(playlistID: playlist.id)
                        } label: {
                            PlaylistCard(playlist: playlist)
                        }
                        .buttonStyle(PressableButtonStyle(scale: 0.97))
                        .contextMenu {
                            Button(role: .destructive) {
                                pendingDeletion = playlist
                            } label: {
                                Label("删除歌单", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
    }

    private var favoritesContent: some View {
        Group {
            if library.favorites.isEmpty {
                EmptyStateView(
                    icon: "heart",
                    title: "还没有收藏",
                    message: "在播放器里点亮爱心，或在歌曲菜单中选择「收藏」。",
                    actionTitle: "去搜索好音乐",
                    action: { app.selectedTab = .search }
                )
            } else {
                trackList(library.favorites)
            }
        }
    }

    private var recentContent: some View {
        Group {
            if library.history.isEmpty {
                EmptyStateView(
                    icon: "clock.arrow.circlepath",
                    title: "还没有播放记录",
                    message: "你播放过的歌曲会出现在这里，方便随时接着听。"
                )
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("按最近播放排序")
                                .font(LXFont.caption(12, weight: .semibold))
                                .foregroundStyle(LXPalette.textPrimary)
                            Text("最多保留 60 条记录")
                                .font(LXFont.caption(11))
                                .foregroundStyle(LXPalette.textTertiary)
                        }
                        Spacer()
                        Button("清空") {
                            showClearHistory = true
                        }
                        .font(LXFont.caption(12, weight: .semibold))
                        .foregroundStyle(LXPalette.textSecondary)
                        .buttonStyle(.plain)
                    }

                    trackList(library.history)
                }
            }
        }
    }

    private var downloadsContent: some View {
        Group {
            if downloads.items.isEmpty {
                EmptyStateView(
                    icon: "arrow.down.circle",
                    title: "还没有下载",
                    message: "在播放器或歌曲菜单中下载线上歌曲，没有网络时也能听。",
                    actionTitle: "去搜索",
                    action: { app.selectedTab = .search }
                )
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(downloads.items.count) 首离线歌曲")
                                .font(LXFont.caption(12, weight: .semibold))
                                .foregroundStyle(LXPalette.textPrimary)
                            Text("共占用 \(downloads.totalBytes.lxByteCount)")
                                .font(LXFont.caption(11))
                                .foregroundStyle(LXPalette.textTertiary)
                        }
                        Spacer()
                        Button("清空") {
                            showClearDownloads = true
                        }
                        .font(LXFont.caption(12, weight: .semibold))
                        .foregroundStyle(LXPalette.textSecondary)
                        .buttonStyle(.plain)
                    }

                    VStack(spacing: 0) {
                        ForEach(Array(downloads.items.enumerated()), id: \.element.id) { index, item in
                            DownloadedRow(
                                item: item,
                                context: downloads.items.map { $0.track }
                            )
                            if index < downloads.items.count - 1 {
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
            }
        }
    }

    private func trackList(_ tracks: [Track]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                TrackRow(track: track, context: tracks)
                if index < tracks.count - 1 {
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

    private func createPlaylist() {
        guard let playlist = library.createPlaylist(named: newPlaylistName) else {
            app.showToast("请输入歌单名称", icon: "exclamationmark.triangle.fill")
            return
        }
        Haptic.success()
        app.showToast("已创建歌单「\(playlist.name)」", icon: "music.note.list")
        newPlaylistName = ""
    }
}

private struct PlaylistCard: View {
    let playlist: Playlist

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PlaylistCoverView(tracks: playlist.tracks, seed: playlist.id)

            Text(playlist.name)
                .font(LXFont.body(15, weight: .semibold))
                .foregroundStyle(LXPalette.textPrimary)
                .lineLimit(1)

            HStack(spacing: 4) {
                Image(systemName: "music.note")
                    .font(.system(size: 9, weight: .bold))
                Text("\(playlist.tracks.count) 首")
                    .font(LXFont.caption(11))
            }
            .foregroundStyle(LXPalette.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DownloadedRow: View {
    @EnvironmentObject private var player: PlaybackController
    @EnvironmentObject private var downloads: DownloadManager

    let item: DownloadedTrack
    let context: [Track]

    var body: some View {
        HStack(spacing: 8) {
            Button {
                Haptic.light()
                player.play(item.track, in: context.isEmpty ? [item.track] : context)
            } label: {
                HStack(spacing: 12) {
                    ArtworkView(track: item.track, size: 50, cornerRadius: 14, shadow: false)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.track.title)
                            .font(LXFont.body(14, weight: .semibold))
                            .foregroundStyle(LXPalette.textPrimary)
                            .lineLimit(1)
                        Text(downloadSubtitle)
                            .font(LXFont.caption(11))
                            .foregroundStyle(LXPalette.textSecondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .buttonStyle(.plain)

            Menu {
                TrackMenuItems(track: item.track, context: context.isEmpty ? [item.track] : context)
                Divider()
                Button(role: .destructive) {
                    downloads.delete(item)
                } label: {
                    Label("删除下载", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(LXPalette.textTertiary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("更多操作")
        }
        .padding(.vertical, 7)
        .contextMenu {
            Button(role: .destructive) {
                downloads.delete(item)
            } label: {
                Label("删除下载", systemImage: "trash")
            }
        }
    }

    private var downloadSubtitle: String {
        var parts = [item.track.artist]
        if let quality = item.quality {
            parts.append(quality.shortLabel)
        }
        parts.append(item.fileSize.lxByteCount)
        return parts.joined(separator: " · ")
    }
}
