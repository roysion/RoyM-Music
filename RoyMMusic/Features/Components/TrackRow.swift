import SwiftUI

struct TrackRow: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var player: PlaybackController
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var settings: SettingsStore

    let track: Track
    let context: [Track]
    var index: Int? = nil
    var showIndex: Bool = false
    var onRemoveFromPlaylist: (() -> Void)? = nil
    var onDeleteLocal: (() -> Void)? = nil

    private var isActive: Bool {
        player.currentTrack?.identityKey == track.identityKey
    }

    private var accent: AccentTheme {
        settings.settings.accent
    }

    private var secondaryLine: String {
        switch track.kind {
        case .remote:
            return "\(track.artist) · \(registry.displayName(for: track.sourceID))"
        case .demo:
            return "\(track.artist) · \(track.displayAlbum)"
        case .local, .downloaded:
            return "\(track.artist) · \(track.displayAlbum)"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            if showIndex, let index {
                Text("\(index + 1)")
                    .font(LXFont.caption(12, weight: .semibold))
                    .foregroundStyle(isActive ? accent.primary : LXPalette.textTertiary)
                    .frame(width: 20, alignment: .leading)
            }

            Button {
                Haptic.light()
                player.play(track, in: context.isEmpty ? [track] : context)
            } label: {
                HStack(spacing: 12) {
                    ArtworkView(track: track, size: 52, shadow: false)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(track.title)
                                .font(LXFont.body(15, weight: .semibold))
                                .foregroundStyle(isActive ? accent.primary : LXPalette.textPrimary)
                                .lineLimit(1)

                            if track.alternates.count > 0 {
                                CapsuleTag(text: "多源", tint: accent.primary, filled: false)
                            }
                        }

                        Text(secondaryLine)
                            .font(LXFont.caption(12))
                            .foregroundStyle(LXPalette.textSecondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .buttonStyle(.plain)

            VStack(alignment: .trailing, spacing: 7) {
                if isActive {
                    PlayingIndicator(isPlaying: player.isPlaying)
                        .frame(width: 30, alignment: .trailing)
                } else if let duration = track.duration {
                    Text(duration.lxClock)
                        .font(LXFont.caption(11, weight: .medium))
                        .foregroundStyle(LXPalette.textTertiary)
                        .monospacedDigit()
                }

                Menu {
                    TrackMenuItems(
                        track: track,
                        context: context.isEmpty ? [track] : context,
                        onRemoveFromPlaylist: onRemoveFromPlaylist,
                        onDeleteLocal: onDeleteLocal
                    )
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(LXPalette.textTertiary)
                        .frame(width: 32, height: 26)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("更多操作")
            }
        }
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .contextMenu {
            TrackMenuItems(
                track: track,
                context: context.isEmpty ? [track] : context,
                onRemoveFromPlaylist: onRemoveFromPlaylist,
                onDeleteLocal: onDeleteLocal
            )
        }
    }
}

struct TrackMenuItems: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var player: PlaybackController
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager

    let track: Track
    let context: [Track]
    var onRemoveFromPlaylist: (() -> Void)? = nil
    var onDeleteLocal: (() -> Void)? = nil

    var body: some View {
        Button {
            player.play(track, in: context)
        } label: {
            Label("立即播放", systemImage: "play.fill")
        }

        Button {
            player.playNext(track)
        } label: {
            Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward")
        }

        Button {
            player.enqueue(track)
        } label: {
            Label("加入播放队列", systemImage: "text.append")
        }

        Divider()

        Button {
            library.toggleFavorite(track)
            Haptic.light()
            app.showToast(
                library.isFavorite(track)
                    ? String(localized: "已收藏《\(track.title)》")
                    : String(localized: "已取消收藏《\(track.title)》"),
                icon: library.isFavorite(track) ? "heart.fill" : "heart"
            )
        } label: {
            Label(
                library.isFavorite(track)
                    ? String(localized: "取消收藏")
                    : String(localized: "收藏"),
                systemImage: library.isFavorite(track) ? "heart.slash" : "heart"
            )
        }

        Button {
            app.playlistPickerTrack = track
        } label: {
            Label("添加到歌单", systemImage: "text.badge.plus")
        }

        if track.kind == .remote {
            Button {
                app.startDownload(track)
            } label: {
                Label(
                    downloads.isDownloaded(track)
                        ? String(localized: "已下载")
                        : (downloads.isDownloading(track)
                            ? String(localized: "正在下载…")
                            : String(localized: "下载")),
                    systemImage: downloads.isDownloaded(track) ? "checkmark.circle" : "arrow.down.circle"
                )
            }
            .disabled(downloads.isDownloaded(track) || downloads.isDownloading(track))
        }

        Button {
            Haptic.light()
            Task { @MainActor in
                do {
                    try await ShareCardPresenter.share(track: track)
                } catch {
                    app.showToast(
                        error.localizedDescription,
                        icon: "exclamationmark.triangle.fill"
                    )
                }
            }
        } label: {
            Label("分享卡片", systemImage: "photo.on.rectangle.angled")
        }

        if let shareURL {
            Button {
                do {
                    try SharePresenter.present(fileURL: shareURL)
                    Haptic.light()
                } catch {
                    app.showToast(
                        error.localizedDescription,
                        icon: "exclamationmark.triangle.fill"
                    )
                }
            } label: {
                Label("分享 / 导出", systemImage: "square.and.arrow.up")
            }
        }

        if let onRemoveFromPlaylist {
            Divider()
            Button(role: .destructive, action: onRemoveFromPlaylist) {
                Label("从歌单移除", systemImage: "minus.circle")
            }
        }

        if let onDeleteLocal {
            Divider()
            Button(role: .destructive, action: onDeleteLocal) {
                Label("从本地音乐移除", systemImage: "trash")
            }
        }
    }

    private var shareURL: URL? {
        guard let resource = track.resource else { return nil }
        let url: URL
        switch track.kind {
        case .downloaded:
            url = DiskStore.downloadsDirectory.appendingPathComponent(resource)
        case .local:
            url = DiskStore.localMusicDirectory.appendingPathComponent(resource)
        default:
            return nil
        }
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}
