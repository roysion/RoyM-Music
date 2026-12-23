import SwiftUI
import Foundation
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var library: LibraryStore

    @State private var showNewPlaylist = false
    @State private var newPlaylistName = ""
    @State private var pendingDeletion: Playlist?
    @State private var showClearHistory = false
    @State private var showImporter = false
    @State private var showWeeklyReport = false
    @State private var showBatchDownload = false
    @State private var showDuplicateCleanup = false
    @State private var batchTitle = ""
    @State private var batchTracks: [Track] = []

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
                        app.showToast(
                            String(localized: "已删除歌单「\(playlist.name)」"),
                            icon: "trash"
                        )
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
                    app.showToast(
                        String(localized: "已清空播放记录"),
                        icon: "clock.arrow.circlepath"
                    )
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("只会清空「最近播放」列表，不影响收藏与歌单。")
            }
            .sheet(isPresented: $showWeeklyReport) {
                NavigationStack {
                    ZStack {
                        AuroraBackground()
                        WeeklyListeningReportView(showsDoneButton: true)
                    }
                }
            }
            .sheet(isPresented: $showBatchDownload) {
                BatchDownloadView(title: batchTitle, tracks: batchTracks)
            }
            .sheet(isPresented: $showDuplicateCleanup) {
                DuplicateCleanupView()
            }
            .overlay {
                LibraryImportCoordinator(isPresented: $showImporter)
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
                LibraryHeaderSubtitle(tab: app.libraryTab)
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

            Menu {
                Button {
                    showImporter = true
                } label: {
                    Label("导入 M3U / JSON", systemImage: "square.and.arrow.down")
                }
                Button {
                    showWeeklyReport = true
                } label: {
                    Label("本周收听报告", systemImage: "chart.bar.xaxis")
                }
                Divider()
                NavigationLink {
                    StorageManagementView()
                } label: {
                    Label("存储管理", systemImage: "internaldrive")
                }
                Button {
                    showDuplicateCleanup = true
                } label: {
                    Label("清理重复歌曲", systemImage: "square.on.square")
                }
            } label: {
                headerIcon("ellipsis")
            }
            .accessibilityLabel("导入、报告、存储与重复歌曲清理")

            LXIconButton(systemName: "plus", size: 40) {
                showNewPlaylist = true
            }
            .accessibilityLabel("新建歌单")
        }
    }

    private func headerIcon(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(LXPalette.textPrimary)
            .frame(width: 40, height: 40)
            .background(Circle().fill(LXPalette.card.opacity(0.72)))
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
            LibraryDownloadsTab()
        }
    }

    private var playlistsContent: some View {
        LazyVStack(alignment: .leading, spacing: 18) {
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

            LibraryStorageSummaryCard()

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
                LazyVStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(library.favorites.count) 首喜欢的歌曲")
                                .font(LXFont.caption(12, weight: .semibold))
                                .foregroundStyle(LXPalette.textPrimary)
                            Text("可选择线上歌曲批量下载")
                                .font(LXFont.caption(11))
                                .foregroundStyle(LXPalette.textTertiary)
                        }
                        Spacer()
                        Button {
                            Haptic.light()
                            batchTitle = String(localized: "LibraryTab.favorites")
                            batchTracks = library.favorites
                            showBatchDownload = true
                        } label: {
                            Label("批量下载", systemImage: "arrow.down.circle")
                                .font(LXFont.caption(12, weight: .semibold))
                                .foregroundStyle(LXPalette.textPrimary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Capsule().fill(LXPalette.card.opacity(0.72)))
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8))
                        }
                        .buttonStyle(.plain)
                    }

                    trackList(library.favorites)
                }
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
                LazyVStack(alignment: .leading, spacing: 14) {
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

    private func trackList(_ tracks: [Track]) -> some View {
        LazyVStack(spacing: 0) {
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
            app.showToast(String(localized: "请输入歌单名称"), icon: "exclamationmark.triangle.fill")
            return
        }
        Haptic.success()
        app.showToast(
            String(localized: "已创建歌单「\(playlist.name)」"),
            icon: "music.note.list"
        )
        newPlaylistName = ""
    }
}

/// Header subtitle split out so the library root does not observe
/// `DownloadManager`, whose progress updates fire many times per second.
private struct LibraryHeaderSubtitle: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager

    let tab: LibraryTab

    var body: some View {
        Text(subtitle)
            .font(LXFont.caption(12))
            .foregroundStyle(LXPalette.textSecondary)
            .lineLimit(1)
    }

    private var subtitle: String {
        switch tab {
        case .playlists:
            return String(
                localized: "\(library.playlists.count) 个歌单 · \(library.localTracks.count) 首本地音乐"
            )
        case .favorites:
            return String(localized: "\(library.favorites.count) 首喜欢的歌曲")
        case .recent:
            return String(localized: "\(library.history.count) 条播放记录")
        case .downloads:
            var summary = String(
                localized: "\(downloads.items.count) 首 · \(downloads.totalBytes.lxByteCount)"
            )
            if !downloads.transfers.isEmpty {
                summary += String(localized: " · \(downloads.transfers.count) 个任务")
            }
            return summary
        }
    }
}

/// Storage entry card. File sizes for local tracks are computed off the main
/// actor and only re-read when the local track list changes, instead of being
/// recomputed synchronously on every body evaluation.
private struct LibraryStorageSummaryCard: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager

    @State private var localBytes: Int64 = 0

    private var localResources: [String] {
        library.localTracks.compactMap { track in
            guard let resource = track.resource, !resource.isEmpty else { return nil }
            return resource
        }
    }

    var body: some View {
        NavigationLink {
            StorageManagementView()
        } label: {
            HStack(spacing: 14) {
                SourceIcon(symbol: "internaldrive.fill", tint: Color(hex: "#A78BFA"), size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text("存储管理")
                        .font(LXFont.body(15, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                    Text(
                        "\(downloads.items.count + library.localTracks.count) 个文件 · \((downloads.totalBytes + localBytes).lxByteCount)"
                    )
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
        .accessibilityLabel(
            "存储管理，共 \(downloads.items.count + library.localTracks.count) 个文件"
        )
        .task(id: localResources) {
            await refreshLocalBytes(localResources)
        }
    }

    @MainActor
    private func refreshLocalBytes(_ resources: [String]) async {
        let directory = DiskStore.localMusicDirectory
        let bytes = await Task.detached(priority: .utility) {
            resources.reduce(Int64(0)) { total, resource in
                total + StorageMaintenance.fileSize(
                    at: directory.appendingPathComponent(resource)
                )
            }
        }.value
        guard !Task.isCancelled else { return }
        localBytes = bytes
    }
}

/// Downloads tab. Isolated from `LibraryView` so progress publications only
/// invalidate the downloads UI, not the playlists/favorites/recent tabs.
private struct LibraryDownloadsTab: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var downloads: DownloadManager

    @State private var showClearDownloads = false

    var body: some View {
        let context = downloads.items.map(\.track)
        return Group {
            if downloads.items.isEmpty && downloads.transfers.isEmpty {
                EmptyStateView(
                    icon: "arrow.down.circle",
                    title: "还没有下载",
                    message: "在播放器或歌曲菜单中下载线上歌曲，没有网络时也能听。",
                    actionTitle: "去搜索",
                    action: { app.selectedTab = .search }
                )
            } else {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if !downloads.transfers.isEmpty {
                        transferSection
                    }

                    if !downloads.items.isEmpty {
                        LazyVStack(alignment: .leading, spacing: 14) {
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

                            LazyVStack(spacing: 0) {
                                ForEach(Array(downloads.items.enumerated()), id: \.element.id) { index, item in
                                    DownloadedRow(item: item, context: context)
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
        }
        .confirmationDialog(
            "清空全部下载？",
            isPresented: $showClearDownloads,
            titleVisibility: .visible
        ) {
            Button("清空", role: .destructive) {
                downloads.clearAllDownloads()
                app.showToast(String(localized: "已清空全部下载"), icon: "trash")
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除所有离线音频文件、停止进行中的下载并清除续传数据；歌单和收藏不受影响。")
        }
    }

    private var transferSection: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("下载队列")
                        .font(LXFont.caption(12, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                    Text("\(downloads.transfers.count) 个任务 · 可暂停、继续或重试")
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.textTertiary)
                }
                Spacer()
            }

            if downloads.failedTransferCount > 0 {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(LXPalette.warning)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(downloads.failedTransferCount) 首下载失败")
                            .font(LXFont.caption(12, weight: .semibold))
                            .foregroundStyle(LXPalette.textPrimary)
                        if downloads.retryPendingTransferCount > 0 {
                            Text("其中 \(downloads.retryPendingTransferCount) 首正在等待自动重试")
                                .font(LXFont.caption(10.5))
                                .foregroundStyle(LXPalette.textTertiary)
                        }
                    }
                    Spacer(minLength: 4)
                    Button("重试全部") {
                        Haptic.medium()
                        downloads.retryAllFailedDownloads()
                    }
                    .font(LXFont.caption(12, weight: .semibold))
                    .foregroundStyle(settings.settings.accent.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(settings.settings.accent.primary.opacity(0.12)))
                    .accessibilityLabel("重试全部失败下载")
                }
                .padding(12)
                .background {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(LXPalette.warning.opacity(0.08))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(LXPalette.warning.opacity(0.22), lineWidth: 0.8)
                }
            }

            LazyVStack(spacing: 0) {
                ForEach(Array(downloads.transfers.enumerated()), id: \.element.id) { index, transfer in
                    DownloadTransferRow(transfer: transfer)
                    if index < downloads.transfers.count - 1 {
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

/// Owns the playlist importer so `LibraryView` itself does not observe
/// `DownloadManager` (needed to resolve already-downloaded M3U entries).
private struct LibraryImportCoordinator: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager

    @Binding var isPresented: Bool

    @State private var isImportingFiles = false
    @State private var transferReport: PlaylistTransferReport?

    var body: some View {
        ZStack {
            if isImportingFiles {
                importingOverlay
            } else {
                Color.clear
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .fileImporter(
            isPresented: $isPresented,
            allowedContentTypes: importableTypes,
            allowsMultipleSelection: true
        ) { result in
            handleImportSelection(result)
        }
        .sheet(item: $transferReport) { report in
            TransferReportView(report: report)
        }
    }

    private var importableTypes: [UTType] {
        // Files providers can report .m3u/.json with private UTIs that do not
        // conform to the declared text types; accept all data and validate the
        // actual playlist content in importFiles(_:).
        [.data]
    }

    private var importingOverlay: some View {
        ZStack {
            Color.black.opacity(0.22)
                .ignoresSafeArea()

            VStack(spacing: 12) {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(1.1)
                Text("正在导入歌单…")
                    .font(LXFont.caption(12, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 22)
            .background {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(LXPalette.card.opacity(0.72))
                    .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.black.opacity(0.35)))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
            }
        }
    }

    private func handleImportSelection(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            if (error as NSError).code == NSUserCancelledError { return }
            app.showToast(
                String(localized: "无法选择文件：\(error.localizedDescription)"),
                icon: "exclamationmark.triangle.fill"
            )
        case .success(let urls):
            guard !urls.isEmpty else { return }
            Task { @MainActor in
                await importFiles(urls)
            }
        }
    }

    /// Reads the picked M3U/JSON files and imports them. Everything that cannot
    /// be resolved is collected into `PlaylistTransferReport` and shown to the
    /// user, so malformed files never crash or fail silently.
    private func importFiles(_ urls: [URL]) async {
        isImportingFiles = true
        defer { isImportingFiles = false }

        // Reuse existing local/downloaded tracks instead of copying or
        // re-downloading the same file when an M3U points at app-managed media.
        var knownByPath: [String: Track] = [:]
        for track in library.localTracks {
            if let resource = track.resource, !resource.isEmpty {
                let path = DiskStore.localMusicDirectory
                    .appendingPathComponent(resource)
                    .standardizedFileURL
                    .path
                knownByPath[path] = track
            }
        }
        for item in downloads.items {
            knownByPath[downloads.fileURL(for: item).standardizedFileURL.path] = item.track
        }

        var report = PlaylistTransferReport(title: String(localized: "导入结果"))
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
            }

            let name = url.lastPathComponent
            do {
                let data = try Data(contentsOf: url)
                let ext = url.pathExtension.lowercased()
                let isJSON = ext == "json"
                let isM3U = ext == "m3u" || ext == "m3u8" || (!isJSON && looksLikeM3U(data))
                let part: PlaylistTransferReport

                if isM3U {
                    part = await library.importM3UFile(
                        data: data,
                        fileName: name,
                        baseDirectory: url.deletingLastPathComponent(),
                        registry: registry,
                        knownTracksByPath: knownByPath
                    )
                } else if isJSON {
                    part = library.importJSONFile(data: data, fileName: name)
                } else if let text = String(data: data, encoding: .utf8) {
                    let trimmed = text.lxTrimmed
                    if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
                        part = library.importJSONFile(data: data, fileName: name)
                    } else {
                        var fallback = PlaylistTransferReport(
                            title: String(localized: "导入结果")
                        )
                        fallback.failures.append(
                            String(localized: "\(name)：无法识别的文件格式，仅支持 M3U/M3U8 歌单与 JSON。")
                        )
                        part = fallback
                    }
                } else {
                    var fallback = PlaylistTransferReport(
                        title: String(localized: "导入结果")
                    )
                    fallback.failures.append(
                        String(localized: "\(name)：无法识别的文件格式，仅支持 M3U/M3U8 歌单与 JSON。")
                    )
                    part = fallback
                }
                report.merge(part)
            } catch {
                report.failures.append(
                    String(localized: "\(name)：无法读取文件（\(error.localizedDescription)）")
                )
            }
        }

        if report.importedPlaylists.isEmpty,
           report.addedTracks == 0,
           report.restoredFavorites == 0,
           report.skipped.isEmpty,
           report.failures.isEmpty {
            report.failures.append(String(localized: "没有找到可导入的内容。"))
        }

        transferReport = report
        if report.hasIssues {
            app.showToast(
                String(
                    localized: "导入完成，但有 \(report.skipped.count + report.failures.count) 条需要查看"
                ),
                icon: "exclamationmark.triangle.fill"
            )
        } else {
            Haptic.success()
            app.showToast(
                String(
                    localized: "已导入 \(report.importedPlaylists.count) 个歌单、\(report.addedTracks) 首歌曲"
                ),
                icon: "square.and.arrow.down"
            )
        }
    }

    private func looksLikeM3U(_ data: Data) -> Bool {
        guard let text = String(data: data.prefix(256), encoding: .utf8) else { return false }
        let trimmed = text.lxTrimmed
        return trimmed.hasPrefix("#EXTM3U") || trimmed.hasPrefix("#EXTINF") || trimmed.hasPrefix("roym://")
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
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var player: PlaybackController
    @EnvironmentObject private var downloads: DownloadManager

    @State private var editingItem: DownloadedTrack?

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
                Button {
                    editingItem = item
                } label: {
                    Label("编辑信息", systemImage: "pencil")
                }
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
            Button {
                editingItem = item
            } label: {
                Label("编辑信息", systemImage: "pencil")
            }
            Button {
                share(item)
            } label: {
                Label("分享 / 导出", systemImage: "square.and.arrow.up")
            }
            Button(role: .destructive) {
                downloads.delete(item)
            } label: {
                Label("删除下载", systemImage: "trash")
            }
        }
        .sheet(item: $editingItem) { item in
            TrackMetadataEditSheet(target: .downloaded(item))
        }
    }

    private func share(_ item: DownloadedTrack) {
        let url = downloads.fileURL(for: item)
        guard FileManager.default.fileExists(atPath: url.path) else {
            app.showToast(
                String(localized: "找不到这个下载文件"),
                icon: "exclamationmark.triangle.fill"
            )
            return
        }
        do {
            try SharePresenter.present(fileURL: url)
            Haptic.light()
        } catch {
            app.showToast(
                error.localizedDescription,
                icon: "exclamationmark.triangle.fill"
            )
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

private struct DownloadTransferRow: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var downloads: DownloadManager

    let transfer: DownloadTransfer

    var body: some View {
        HStack(spacing: 8) {
            ArtworkView(track: transfer.track, size: 46, cornerRadius: 13, shadow: false)

            VStack(alignment: .leading, spacing: 4) {
                Text(transfer.track.title)
                    .font(LXFont.body(14, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(LXFont.caption(11))
                    .foregroundStyle(LXPalette.textSecondary)
                    .lineLimit(1)

                if transfer.state == .downloading {
                    ProgressView(value: transfer.progress ?? 0)
                        .tint(settings.settings.accent.primary)
                        .accessibilityLabel("《\(transfer.track.title)》下载进度")
                        .accessibilityValue(progressText)
                } else if let message = transfer.message, !message.isEmpty {
                    Text(AppLocalization.string(message))
                        .font(LXFont.caption(10))
                        .foregroundStyle(transfer.state == .failed ? LXPalette.warning : LXPalette.textTertiary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                } else if transfer.hasResumeData {
                    Text("已保存续传数据，可继续下载。")
                        .font(LXFont.caption(10))
                        .foregroundStyle(LXPalette.textTertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                primaryAction()
            } label: {
                Image(systemName: primaryIcon)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(settings.settings.accent.primary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(primaryAccessibilityLabel)

            Menu {
                Button {
                    Haptic.light()
                    downloads.pauseDownload(transfer.track)
                } label: {
                    Label("暂停下载", systemImage: "pause.circle")
                }
                .disabled(transfer.state != .downloading)

                Button {
                    Haptic.light()
                    downloads.resumeDownload(transfer.track)
                } label: {
                    Label("继续下载", systemImage: "play.circle")
                }
                .disabled(transfer.state != .paused)

                Button {
                    Haptic.light()
                    downloads.retryDownload(transfer.track)
                } label: {
                    Label("重试下载", systemImage: "arrow.clockwise.circle")
                }
                .disabled(transfer.state == .downloading)

                Divider()

                Button(role: .destructive) {
                    downloads.cancelDownload(transfer.track)
                    app.showToast(
                        String(localized: "已移除下载任务《\(transfer.track.title)》"),
                        icon: "xmark.circle"
                    )
                } label: {
                    Label("移除任务", systemImage: "xmark.circle")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(LXPalette.textTertiary)
                    .frame(width: 28, height: 32)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("更多下载操作")
        }
        .padding(.vertical, 7)
    }

    private var subtitle: String {
        var parts = [transfer.track.artist]
        switch transfer.state {
        case .downloading:
            parts.append(String(localized: "正在下载"))
        case .paused:
            parts.append(
                transfer.hasResumeData
                    ? String(localized: "已暂停 · 可续传")
                    : String(localized: "已暂停 · 无续传数据")
            )
        case .failed:
            parts.append(
                transfer.hasResumeData
                    ? String(localized: "下载失败 · 可续传")
                    : String(localized: "下载失败")
            )
        }
        return parts.joined(separator: " · ")
    }

    private var progressText: String {
        guard let progress = transfer.progress else { return String(localized: "未知") }
        return "\(Int((progress * 100).rounded()))%"
    }

    private var primaryIcon: String {
        switch transfer.state {
        case .downloading: return "pause.circle.fill"
        case .paused: return "play.circle.fill"
        case .failed: return "arrow.clockwise.circle.fill"
        }
    }

    private var primaryAccessibilityLabel: String {
        switch transfer.state {
        case .downloading:
            return String(localized: "暂停《\(transfer.track.title)》的下载")
        case .paused:
            return String(localized: "继续下载《\(transfer.track.title)》")
        case .failed:
            return String(localized: "重试下载《\(transfer.track.title)》")
        }
    }

    private func primaryAction() {
        Haptic.light()
        switch transfer.state {
        case .downloading:
            downloads.pauseDownload(transfer.track)
        case .paused:
            downloads.resumeDownload(transfer.track)
        case .failed:
            downloads.retryDownload(transfer.track)
        }
    }
}

// MARK: - Import report

/// Shows what an M3U/JSON import did, including every entry that had to be
/// skipped. Presented as a sheet from `LibraryView` after `fileImporter`.
struct TransferReportView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settings: SettingsStore

    let report: PlaylistTransferReport

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        summaryCard

                        if !report.skipped.isEmpty {
                            issueCard(
                                title: "已跳过的条目",
                                icon: "minus.circle.fill",
                                tint: LXPalette.warning,
                                lines: report.skipped
                            )
                        }

                        if !report.failures.isEmpty {
                            issueCard(
                                title: "导入失败",
                                icon: "xmark.octagon.fill",
                                tint: LXPalette.danger,
                                lines: report.failures
                            )
                        }

                        if !report.hasIssues {
                            Text("全部内容都已导入。")
                                .font(LXFont.caption(12))
                                .foregroundStyle(LXPalette.textSecondary)
                                .frame(maxWidth: .infinity, alignment: .center)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 26)
                }
                .scrollIndicators(.hidden)
            }
            .navigationTitle(Text(AppLocalization.string(report.title)))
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
    }

    private var summaryCard: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                SourceIcon(
                    symbol: report.hasIssues ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
                    tint: report.hasIssues ? LXPalette.warning : settings.settings.accent.primary,
                    size: 44
                )
                VStack(alignment: .leading, spacing: 3) {
                    Text(
                        report.hasIssues
                            ? String(localized: "部分内容已导入")
                            : String(localized: "导入完成")
                    )
                        .font(LXFont.body(15, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                    Text(summaryLine)
                        .font(LXFont.caption(12))
                        .foregroundStyle(LXPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
            }

            if !report.importedPlaylists.isEmpty {
                Divider().overlay(LXPalette.divider)
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(report.importedPlaylists.enumerated()), id: \.offset) { _, name in
                        HStack(spacing: 8) {
                            Image(systemName: "music.note.list")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(settings.settings.accent.primary)
                            Text(name)
                                .font(LXFont.caption(12, weight: .semibold))
                                .foregroundStyle(LXPalette.textPrimary)
                                .lineLimit(2)
                        }
                    }
                }
            }

            if report.duplicateTracks > 0 || report.importedLocalFiles > 0 || report.restoredFavorites > 0 {
                Divider().overlay(LXPalette.divider)
                VStack(alignment: .leading, spacing: 6) {
                    if report.duplicateTracks > 0 {
                        statLine(
                            "重复歌曲已合并",
                            value: String(localized: "\(report.duplicateTracks) 首")
                        )
                    }
                    if report.importedLocalFiles > 0 {
                        statLine(
                            "导入本地文件",
                            value: String(localized: "\(report.importedLocalFiles) 首")
                        )
                    }
                    if report.restoredFavorites > 0 {
                        statLine(
                            "恢复收藏",
                            value: String(localized: "\(report.restoredFavorites) 首")
                        )
                    }
                }
            }
        }
        .padding(16)
        .lxGlass(radius: 24)
    }

    private var summaryLine: String {
        var parts: [String] = []
        if !report.importedPlaylists.isEmpty {
            parts.append(
                String(localized: "新建/恢复 \(report.importedPlaylists.count) 个歌单")
            )
        }
        parts.append(String(localized: "新增 \(report.addedTracks) 首歌曲"))
        if !report.skipped.isEmpty {
            parts.append(String(localized: "跳过 \(report.skipped.count) 条"))
        }
        if !report.failures.isEmpty {
            parts.append(String(localized: "失败 \(report.failures.count) 条"))
        }
        return parts.joined(separator: " · ")
    }

    private func statLine(_ title: String, value: String) -> some View {
        HStack {
            Text(AppLocalization.string(title))
                .font(LXFont.caption(12))
                .foregroundStyle(LXPalette.textSecondary)
            Spacer()
            Text(value)
                .font(LXFont.caption(12, weight: .semibold))
                .foregroundStyle(LXPalette.textPrimary)
                .monospacedDigit()
        }
    }

    private func issueCard(
        title: String,
        icon: String,
        tint: Color,
        lines: [String]
    ) -> some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)
                Text("\(AppLocalization.string(title))（\(lines.count)）")
                    .font(LXFont.body(14, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)
                Spacer()
            }

            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(lines.indices, id: \.self) { index in
                    Text(AppLocalization.string(lines[index]))
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(14)
        .background {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(tint.opacity(0.08))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(tint.opacity(0.22), lineWidth: 0.8)
        }
    }
}

// MARK: - Weekly listening report

/// A fully local 7-day report built from `LibraryStore`'s playback log. It can
/// be pushed from a `NavigationLink` or presented in a sheet. Set
/// `showsDoneButton` when presenting it modally.
struct WeeklyListeningReportView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var settings: SettingsStore

    var showsDoneButton: Bool = false

    var body: some View {
        let summary = library.weeklyListeningReport()
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                rangeCard(summary)

                if summary.isEmpty {
                    EmptyStateView(
                        icon: "chart.bar.xaxis",
                        title: "最近 7 天还没有播放记录",
                        message: "播放任意歌曲后，这里会按天汇总播放次数、累计时长，并列出常听歌手与歌曲。"
                    )
                    .padding(.top, 12)
                } else {
                    dayCard(summary)
                    artistsCard(summary)
                    songsCard(summary)
                }

                Text("统计基于本机最近 7 天的播放记录，不联网。播放次数按开始播放计；累计时长按歌曲时长相加估算，并非实际收听秒数。升级前保存的最近播放没有时间信息，无法计入本报告。")
                    .font(LXFont.caption(11))
                    .foregroundStyle(LXPalette.textTertiary)
                    .lineSpacing(4)
                    .padding(.horizontal, 4)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 26)
        }
        .scrollIndicators(.hidden)
        .background(Color.clear)
        .navigationTitle("本周收听报告")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            if showsDoneButton {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                    .font(LXFont.body(15, weight: .semibold))
                }
            }
        }
    }

    private func rangeCard(_ summary: WeeklyListeningReport) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                SourceIcon(symbol: "chart.bar.xaxis", tint: settings.settings.accent.primary, size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(dateRangeText(summary))
                        .font(LXFont.body(15, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                    Text("最近 7 天 · 仅保存在本机")
                        .font(LXFont.caption(12))
                        .foregroundStyle(LXPalette.textSecondary)
                }
                Spacer(minLength: 4)
            }

            Divider().overlay(LXPalette.divider)

            HStack(alignment: .top, spacing: 8) {
                statColumn(title: "播放次数", value: "\(summary.playCount)")
                statColumn(
                    title: "不同歌曲",
                    value: String(localized: "\(summary.uniqueSongCount) 首")
                )
                statColumn(
                    title: "累计时长",
                    value: summary.totalDuration > 0
                        ? summary.totalDuration.lxSpokenDuration
                        : String(localized: "未知")
                )
            }
        }
        .padding(16)
        .lxGlass(radius: 24)
    }

    private func statColumn(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value)
                .font(LXFont.title(20))
                .foregroundStyle(LXPalette.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
            Text(AppLocalization.string(title))
                .font(LXFont.caption(11))
                .foregroundStyle(LXPalette.textTertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func dateRangeText(_ summary: WeeklyListeningReport) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale.current
        if Locale.preferredLanguages.first?.hasPrefix("zh") == true {
            formatter.dateFormat = "M 月 d 日"
        } else {
            formatter.setLocalizedDateFormatFromTemplate("MMMd")
        }
        return "\(formatter.string(from: summary.startDate)) – \(formatter.string(from: summary.endDate))"
    }

    private func dayCard(_ summary: WeeklyListeningReport) -> some View {
        let maxCount = max(summary.days.map(\.playCount).max() ?? 0, 1)
        return VStack(alignment: .leading, spacing: 14) {
            Text("每日收听")
                .font(LXFont.title(18))
                .foregroundStyle(LXPalette.textPrimary)

            HStack(alignment: .bottom, spacing: 8) {
                ForEach(summary.days) { day in
                    VStack(spacing: 6) {
                        Text(day.playCount > 0 ? "\(day.playCount)" : " ")
                            .font(LXFont.caption(10, weight: .semibold))
                            .foregroundStyle(LXPalette.textSecondary)
                            .monospacedDigit()
                        Capsule()
                            .fill(
                                day.playCount > 0
                                    ? AnyShapeStyle(settings.settings.accent.gradient)
                                    : AnyShapeStyle(LXPalette.textTertiary.opacity(0.18))
                            )
                            .frame(height: barHeight(count: day.playCount, maxCount: maxCount))
                        Text(dayLabel(day.date))
                            .font(LXFont.caption(10, weight: .medium))
                            .foregroundStyle(LXPalette.textTertiary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(16)
        .lxGlass(radius: 24)
    }

    private func barHeight(count: Int, maxCount: Int) -> CGFloat {
        guard count > 0, maxCount > 0 else { return 6 }
        return CGFloat(8 + (Double(count) / Double(maxCount)) * 82)
    }

    private func dayLabel(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale.current
        formatter.setLocalizedDateFormatFromTemplate("EEE")
        return formatter.string(from: date)
    }

    private func artistsCard(_ summary: WeeklyListeningReport) -> some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            Text("常听歌手")
                .font(LXFont.title(18))
                .foregroundStyle(LXPalette.textPrimary)

            if summary.topArtists.isEmpty {
                Text("暂无数据")
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(summary.topArtists.enumerated()), id: \.element.id) { index, artist in
                        HStack(spacing: 10) {
                            Text("\(index + 1)")
                                .font(LXFont.caption(12, weight: .semibold))
                                .foregroundStyle(settings.settings.accent.primary)
                                .frame(width: 18, alignment: .leading)
                            Text(artist.name)
                                .font(LXFont.body(14, weight: .semibold))
                                .foregroundStyle(LXPalette.textPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text("\(artist.playCount) 次")
                                .font(LXFont.caption(11))
                                .foregroundStyle(LXPalette.textSecondary)
                                .monospacedDigit()
                        }
                        .padding(.vertical, 8)

                        if index < summary.topArtists.count - 1 {
                            Divider()
                                .overlay(LXPalette.divider)
                                .padding(.leading, 28)
                        }
                    }
                }
            }
        }
        .padding(16)
        .lxGlass(radius: 24)
    }

    private func songsCard(_ summary: WeeklyListeningReport) -> some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            Text("常听歌曲")
                .font(LXFont.title(18))
                .foregroundStyle(LXPalette.textPrimary)

            if summary.topSongs.isEmpty {
                Text("暂无数据")
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(summary.topSongs.enumerated()), id: \.element.id) { index, song in
                        HStack(spacing: 10) {
                            Text("\(index + 1)")
                                .font(LXFont.caption(12, weight: .semibold))
                                .foregroundStyle(settings.settings.accent.primary)
                                .frame(width: 18, alignment: .leading)

                            ArtworkView(track: song.track, size: 44, cornerRadius: 12, shadow: false)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(song.track.title)
                                    .font(LXFont.body(14, weight: .semibold))
                                    .foregroundStyle(LXPalette.textPrimary)
                                    .lineLimit(1)
                                Text(songSubtitle(song))
                                    .font(LXFont.caption(11))
                                    .foregroundStyle(LXPalette.textSecondary)
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 4)

                            Text("\(song.playCount) 次")
                                .font(LXFont.caption(11))
                                .foregroundStyle(LXPalette.textSecondary)
                                .monospacedDigit()
                        }
                        .padding(.vertical, 7)

                        if index < summary.topSongs.count - 1 {
                            Divider()
                                .overlay(LXPalette.divider)
                                .padding(.leading, 28)
                        }
                    }
                }
            }
        }
        .padding(16)
        .lxGlass(radius: 24)
    }

    private func songSubtitle(_ song: WeeklyListeningReport.Song) -> String {
        var parts = [song.track.artist]
        if song.duration > 0 {
            parts.append(song.duration.lxSpokenDuration)
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Batch download

/// Multi-select download picker for a playlist or the favorites list. It reuses
/// `DownloadManager.downloadBatch`, so source resolution, quality preference and
/// already-downloaded/downloading guards all come from the existing manager.
struct BatchDownloadView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var downloads: DownloadManager

    let title: String
    let tracks: [Track]
    /// De-duplicated once at presentation time instead of on every render while
    /// downloads publish progress updates.
    private let uniqueTracks: [Track]

    @State private var selected: Set<String> = []
    @State private var didPrepare = false
    @State private var isRunning = false
    @State private var result: BatchDownloadResult?
    @State private var runTask: Task<Void, Never>?

    init(title: String, tracks: [Track]) {
        self.title = title
        self.tracks = tracks
        var seen = Set<String>()
        var list: [Track] = []
        list.reserveCapacity(tracks.count)
        for track in tracks where seen.insert(track.identityKey).inserted {
            list.append(track)
        }
        self.uniqueTracks = list
    }

    private var selectableTracks: [Track] {
        uniqueTracks.filter { track in
            track.kind == .remote && !downloads.isDownloaded(track) && !downloads.isDownloading(track)
        }
    }

    private var pendingSelection: [Track] {
        selectableTracks.filter { selected.contains($0.identityKey) }
    }

    private var downloadedCount: Int {
        uniqueTracks.filter { downloads.isDownloaded($0) }.count
    }

    private var downloadingCount: Int {
        uniqueTracks.filter { downloads.isDownloading($0) }.count
    }

    private var offlineCount: Int {
        uniqueTracks.filter { $0.kind != .remote }.count
    }

    private var allSelected: Bool {
        !selectableTracks.isEmpty && selectableTracks.allSatisfy { selected.contains($0.identityKey) }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        summaryCard

                        if uniqueTracks.isEmpty {
                            EmptyStateView(
                                icon: "arrow.down.circle",
                                title: "没有可下载的歌曲",
                                message: "这个列表里还没有歌曲。"
                            )
                        } else {
                            listHeader
                            trackList
                        }

                        if let result {
                            resultCard(result)
                        }

                        Text("下载使用已启用的音源与当前音质偏好；只有线上音源的歌曲可以下载，本地与示例曲目无需下载。")
                            .font(LXFont.caption(11))
                            .foregroundStyle(LXPalette.textTertiary)
                            .lineSpacing(4)
                            .padding(.horizontal, 4)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                }
                .scrollIndicators(.hidden)
            }
            .navigationTitle("批量下载")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("完成") {
                        dismiss()
                    }
                    .font(LXFont.body(15, weight: .semibold))
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bottomBar
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .onAppear(perform: prepareSelection)
    }

    private var summaryCard: some View {
        HStack(spacing: 12) {
            SourceIcon(symbol: "arrow.down.circle.fill", tint: settings.settings.accent.primary, size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text("从「\(title)」选择要下载的歌曲")
                    .font(LXFont.body(15, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)
                    .lineLimit(2)
                Text("已下载 \(downloadedCount) · 下载中 \(downloadingCount) · 本地/示例 \(offlineCount)")
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .lxGlass(radius: 24)
    }

    private var listHeader: some View {
        HStack {
            Text("可下载 \(selectableTracks.count) 首")
                .font(LXFont.caption(12, weight: .semibold))
                .foregroundStyle(LXPalette.textPrimary)
            Spacer()
            Button(
                allSelected
                    ? String(localized: "取消全选")
                    : String(localized: "全选")
            ) {
                Haptic.selection()
                if allSelected {
                    selected.removeAll()
                } else {
                    selected = Set(selectableTracks.map(\.identityKey))
                }
            }
            .font(LXFont.caption(12, weight: .semibold))
            .foregroundStyle(settings.settings.accent.primary)
            .buttonStyle(.plain)
            .disabled(selectableTracks.isEmpty || isRunning)
        }
    }

    private var trackList: some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(uniqueTracks.enumerated()), id: \.element.id) { index, track in
                row(track)
                if index < uniqueTracks.count - 1 {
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

    private func row(_ track: Track) -> some View {
        let downloaded = downloads.isDownloaded(track)
        let downloading = downloads.isDownloading(track)
        let canSelect = track.kind == .remote && !downloaded && !downloading
        let isSelected = selected.contains(track.identityKey) && canSelect

        return Button {
            guard canSelect, !isRunning else { return }
            Haptic.selection()
            if isSelected {
                selected.remove(track.identityKey)
            } else {
                selected.insert(track.identityKey)
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : (canSelect ? "circle" : "slash.circle"))
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(isSelected ? settings.settings.accent.primary : LXPalette.textTertiary)

                ArtworkView(track: track, size: 46, cornerRadius: 13, shadow: false)

                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title)
                        .font(LXFont.body(14, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                        .lineLimit(1)
                    Text(statusText(track, downloaded: downloaded, downloading: downloading))
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if downloading {
                    ProgressView()
                        .tint(LXPalette.textSecondary)
                        .scaleEffect(0.8)
                } else if downloaded {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(LXPalette.success)
                }
            }
            .padding(.vertical, 7)
            .contentShape(Rectangle())
            .opacity(canSelect || downloaded || downloading ? 1 : 0.55)
        }
        .buttonStyle(.plain)
        .disabled(!canSelect || isRunning)
        .accessibilityLabel("\(track.title)，\(statusText(track, downloaded: downloaded, downloading: downloading))")
    }

    private func statusText(_ track: Track, downloaded: Bool, downloading: Bool) -> String {
        if downloading {
            return String(localized: "\(track.artist) · 正在下载…")
        }
        if downloaded {
            return String(localized: "\(track.artist) · 已下载")
        }
        switch track.kind {
        case .remote:
            return String(localized: "\(track.artist) · 可下载")
        case .demo:
            return String(localized: "\(track.artist) · 示例音源，无需下载")
        case .local:
            return String(localized: "\(track.artist) · 本地音乐，无需下载")
        case .downloaded:
            return String(localized: "\(track.artist) · 已下载")
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 8) {
            Button {
                startBatch()
            } label: {
                HStack(spacing: 8) {
                    if isRunning {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 13, weight: .bold))
                    }
                    Text(
                        isRunning
                            ? String(localized: "正在下载…")
                            : String(localized: "下载所选（\(pendingSelection.count)）")
                    )
                        .font(LXFont.body(15, weight: .semibold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(Capsule().fill(settings.settings.accent.gradient))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))
                .shadow(color: settings.settings.accent.primary.opacity(0.32), radius: 16, x: 0, y: 8)
                .opacity(pendingSelection.isEmpty || isRunning ? 0.5 : 1)
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(pendingSelection.isEmpty || isRunning)

            Text("逐个下载，已下载或正在下载的歌曲会自动跳过；关闭此页后下载仍会继续。")
                .font(LXFont.caption(11))
                .foregroundStyle(LXPalette.textTertiary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background {
            LinearGradient(
                colors: [LXPalette.background.opacity(0), LXPalette.background.opacity(0.92)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
        }
    }

    private func prepareSelection() {
        guard !didPrepare else { return }
        didPrepare = true
        selected = Set(selectableTracks.map(\.identityKey))
    }

    private func startBatch() {
        guard !isRunning else { return }
        let queue = pendingSelection
        guard !queue.isEmpty else { return }
        Haptic.medium()
        isRunning = true
        result = nil
        runTask = Task { @MainActor in
            let outcome = await downloads.downloadBatch(queue)
            result = outcome
            isRunning = false
            runTask = nil

            if outcome.isCancelled {
                app.showToast(String(localized: "已停止批量下载"), icon: "stop.circle")
            } else if outcome.completed.isEmpty {
                if outcome.failed.isEmpty {
                    let queued = outcome.queuedForWiFi + outcome.queuedForLowPower
                    if queued > 0 {
                        app.showToast(
                            String(localized: "已加入等待队列，条件满足后自动继续"),
                            icon: "pause.circle"
                        )
                    } else {
                        app.showToast(
                            String(localized: "没有新的歌曲需要下载"),
                            icon: "checkmark.circle"
                        )
                    }
                } else if outcome.queuedForRetry > 0,
                          outcome.queuedForRetry == outcome.failed.count {
                    app.showToast(
                        String(localized: "\(outcome.queuedForRetry) 首下载失败，将自动重试"),
                        icon: "arrow.clockwise.circle"
                    )
                } else {
                    app.showToast(
                        String(localized: "批量下载未完成，\(outcome.failed.count) 首失败"),
                        icon: "exclamationmark.triangle.fill"
                    )
                }
            } else if outcome.failed.isEmpty {
                let queued = outcome.queuedForWiFi + outcome.queuedForLowPower
                if queued > 0 {
                    app.showToast(
                        String(
                            localized: "已下载 \(outcome.completed.count) 首，另有 \(queued) 首等待条件"
                        ),
                        icon: "arrow.down.circle.fill"
                    )
                } else {
                    app.showToast(
                        String(localized: "已下载 \(outcome.completed.count) 首歌曲"),
                        icon: "arrow.down.circle.fill"
                    )
                }
            } else {
                app.showToast(
                    String(
                        localized: "已下载 \(outcome.completed.count) 首，另有 \(outcome.failed.count) 首失败"
                    ),
                    icon: "exclamationmark.triangle.fill"
                )
            }
        }
    }

    private func resultCard(_ result: BatchDownloadResult) -> some View {
        let hasQueued = result.queuedForWiFi + result.queuedForLowPower + result.queuedForRetry > 0
        let showsSuccess = result.failed.isEmpty && !hasQueued && !result.isCancelled
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: showsSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(showsSuccess ? LXPalette.success : LXPalette.warning)
                Text("本次批量下载结果")
                    .font(LXFont.body(14, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)
                Spacer()
            }

            Text(resultSummary(result))
                .font(LXFont.caption(12))
                .foregroundStyle(LXPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if !result.failed.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(result.failed.indices, id: \.self) { index in
                        Text(AppLocalization.string(result.failed[index]))
                            .font(LXFont.caption(11))
                            .foregroundStyle(LXPalette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .padding(14)
        .background {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(showsSuccess ? LXPalette.success.opacity(0.08) : LXPalette.warning.opacity(0.10))
        }
        .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(
                    showsSuccess ? LXPalette.success.opacity(0.18) : LXPalette.warning.opacity(0.24),
                    lineWidth: 0.8
                )
        }
    }

    private func resultSummary(_ result: BatchDownloadResult) -> String {
        var parts: [String] = [
            String(localized: "已下载 \(result.completed.count) 首")
        ]
        if result.skippedDownloaded > 0 {
            parts.append(String(localized: "跳过已下载 \(result.skippedDownloaded) 首"))
        }
        if result.skippedDownloading > 0 {
            parts.append(String(localized: "跳过下载中 \(result.skippedDownloading) 首"))
        }
        if result.unsupported > 0 {
            parts.append(String(localized: "本地/示例 \(result.unsupported) 首"))
        }
        if result.queuedForWiFi > 0 {
            parts.append(String(localized: "等待 Wi-Fi \(result.queuedForWiFi) 首"))
        }
        if result.queuedForLowPower > 0 {
            parts.append(String(localized: "等待退出低电量 \(result.queuedForLowPower) 首"))
        }
        let retryCount = result.queuedForRetry
        let permanentFailureCount = max(0, result.failed.count - retryCount)
        if retryCount > 0 {
            parts.append(String(localized: "将自动重试 \(retryCount) 首"))
        }
        if permanentFailureCount > 0 {
            parts.append(String(localized: "失败 \(permanentFailureCount) 首"))
        }
        if result.isCancelled {
            parts.append(String(localized: "已取消"))
        }
        return parts.joined(separator: " · ")
    }
}
