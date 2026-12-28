import Foundation
import Combine
import UIKit
import SwiftUI

enum AppTab: String, CaseIterable, Identifiable, Hashable {
    case home
    case search
    case library
    case sources

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return String(localized: "首页")
        case .search: return String(localized: "搜索")
        case .library: return String(localized: "音乐库")
        case .sources: return String(localized: "音源")
        }
    }

    var iconName: String {
        switch self {
        case .home: return "house.fill"
        case .search: return "magnifyingglass"
        case .library: return "square.stack.fill"
        case .sources: return "antenna.radiowaves.left.and.right"
        }
    }
}

enum LibraryTab: String, CaseIterable, Identifiable, Hashable {
    case playlists
    case favorites
    case recent
    case downloads

    var id: String { rawValue }

    var title: String {
        switch self {
        case .playlists: return String(localized: "LibraryTab.playlists")
        case .favorites: return String(localized: "LibraryTab.favorites")
        case .recent: return String(localized: "最近")
        case .downloads: return String(localized: "LibraryTab.downloads")
        }
    }
}

struct ToastMessage: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let icon: String
}

@MainActor
final class AppModel: ObservableObject {
    @Published var selectedTab: AppTab = .home
    @Published var libraryTab: LibraryTab = .playlists
    @Published var isPlayerPresented = false
    @Published var isSettingsPresented = false
    @Published var playlistPickerTrack: Track?
    @Published var toast: ToastMessage?

    let settings: SettingsStore
    let registry: SourceRegistry
    let library: LibraryStore
    let lxSources: LXSourceManager
    let musicFreeSources: MusicFreeSourceManager
    let homeFeed: HomeFeedStore
    let downloads: DownloadManager
    let resolver: MediaResolver
    let player: PlaybackController
    let search: SearchService
    let lyrics: LyricsService
    let lyricsActivity: NowPlayingLyricsCoordinator
    let updates: UpdateManager
    let sourceHealth: SourceHealthCenter

    private var cancellables: Set<AnyCancellable> = []
    private var toastTask: Task<Void, Never>?

    init() {
        let settings = SettingsStore()
        let registry = SourceRegistry()
        let lxSources = LXSourceManager()
        registry.lxSources = lxSources
        let musicFreeSources = MusicFreeSourceManager()
        registry.musicFreeSources = musicFreeSources
        let sourceHealth = SourceHealthCenter(
            registry: registry,
            lxSources: lxSources,
            musicFreeSources: musicFreeSources
        )
        let homeFeed = HomeFeedStore()
        let library = LibraryStore()
        let downloads = DownloadManager(registry: registry, settings: settings)
        let resolver = MediaResolver(registry: registry, downloads: downloads)
        let player = PlaybackController(
            resolver: resolver,
            library: library,
            settings: settings,
            registry: registry
        )
        let search = SearchService(registry: registry)
        let lyrics = LyricsService(registry: registry, settings: settings)
        let lyricsActivity = NowPlayingLyricsCoordinator(
            player: player,
            lyricsService: lyrics,
            settings: settings
        )
        let updates = UpdateManager()

        self.settings = settings
        self.registry = registry
        self.library = library
        self.lxSources = lxSources
        self.musicFreeSources = musicFreeSources
        self.homeFeed = homeFeed
        self.downloads = downloads
        self.resolver = resolver
        self.player = player
        self.search = search
        self.lyrics = lyrics
        self.lyricsActivity = lyricsActivity
        self.updates = updates
        self.sourceHealth = sourceHealth

        player.$errorMessage
            .dropFirst()
            .compactMap { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] message in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.toast?.message != message {
                        self.showToast(message, icon: "exclamationmark.triangle.fill")
                    }
                }
            }
            .store(in: &cancellables)
    }

    func openLibrary(_ tab: LibraryTab) {
        libraryTab = tab
        selectedTab = .library
    }

    func openPlayer() {
        guard player.currentTrack != nil else { return }
        isPlayerPresented = true
    }

    func startDownload(_ track: Track) {
        guard track.kind == .remote else {
            showToast(String(localized: "内置与本地曲目已经离线可用"), icon: "checkmark.circle.fill")
            return
        }
        if downloads.isDownloaded(track) {
            showToast(
                String(localized: "《\(track.title)》已下载，可在音乐库的「下载」中查看"),
                icon: "arrow.down.circle.fill"
            )
            return
        }
        if downloads.isDownloading(track) {
            showToast(String(localized: "《\(track.title)》正在下载中"), icon: "arrow.down.circle")
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.downloads.download(track)
                self.showToast(
                    String(localized: "《\(track.title)》下载完成"),
                    icon: "arrow.down.circle.fill"
                )
            } catch {
                self.showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill")
            }
        }
    }

    func clearImageCache() {
        ImageCache.shared.clear()
        URLCache.shared.removeAllCachedResponses()
        showToast(String(localized: "已清理图片与网络缓存"), icon: "sparkles")
    }

    func resetAllData() {
        toastTask?.cancel()
        sourceHealth.reset()
        player.stop()
        player.clearAllPlaybackPreferences()
        downloads.reset()
        library.reset()
        registry.reset()
        lxSources.reset()
        musicFreeSources.reset()
        homeFeed.reset()
        settings.reset()
        search.reset()
        lyrics.clearCache()
        lyricsActivity.stop()
        ImageCache.shared.clear()
        URLCache.shared.removeAllCachedResponses()
        selectedTab = .home
        libraryTab = .playlists
        isPlayerPresented = false
        playlistPickerTrack = nil
        showToast(String(localized: "已恢复初始状态"), icon: "arrow.counterclockwise.circle.fill")
    }

    func showToast(_ message: String, icon: String = "checkmark.circle.fill") {
        let item = ToastMessage(message: message, icon: icon)
        toastTask?.cancel()
        // RootView scopes the toast transition to its overlay, so changing the
        // published value must not open a full-screen animation transaction.
        toast = item
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            guard !Task.isCancelled else { return }
            guard let self, self.toast?.id == item.id else { return }
            self.toast = nil
        }
    }
}
