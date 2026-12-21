import SwiftUI

struct PlaylistDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var player: PlaybackController
    @EnvironmentObject private var library: LibraryStore

    let playlistID: String

    @State private var showPicker = false
    @State private var showRename = false
    @State private var showDeleteConfirm = false
    @State private var newName = ""

    private var playlist: Playlist? {
        library.playlist(withID: playlistID)
    }

    var body: some View {
        ZStack {
            ScrollView {
                if let playlist {
                    VStack(spacing: 24) {
                        header(playlist)

                        if playlist.tracks.isEmpty {
                            EmptyStateView(
                                icon: "music.note.list",
                                title: "歌单还是空的",
                                message: "从内置示例曲目或线上音源搜索歌曲，添加到这个歌单。",
                                actionTitle: "添加歌曲",
                                action: { showPicker = true }
                            )
                        } else {
                            trackList(playlist)
                        }
                    }
                    .padding(.bottom, 26)
                } else {
                    missingView
                }
            }
            .scrollIndicators(.hidden)
            .background(Color.clear)
        }
        .navigationTitle("歌单")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            if let playlist {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            newName = playlist.name
                            showRename = true
                        } label: {
                            Label("重命名", systemImage: "pencil")
                        }
                        Button {
                            showPicker = true
                        } label: {
                            Label("添加歌曲", systemImage: "plus")
                        }
                        Divider()
                        Button(role: .destructive) {
                            showDeleteConfirm = true
                        } label: {
                            Label("删除歌单", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 19, weight: .semibold))
                    }
                    .accessibilityLabel("歌单更多操作")
                }
            }
        }
        .sheet(isPresented: $showPicker) {
            TrackPickerView(playlistID: playlistID)
        }
        .alert("重命名歌单", isPresented: $showRename) {
            TextField("歌单名称", text: $newName)
            Button("取消", role: .cancel) {}
            Button("保存") {
                if library.renamePlaylist(id: playlistID, to: newName) {
                    app.showToast("已重命名歌单")
                } else {
                    app.showToast("请输入歌单名称", icon: "exclamationmark.triangle.fill")
                }
            }
            .disabled(newName.lxTrimmed.isEmpty)
        }
        .confirmationDialog(
            "删除歌单？",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let playlist {
                    library.deletePlaylist(id: playlist.id)
                    app.showToast("已删除歌单「\(playlist.name)」", icon: "trash")
                }
                dismiss()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后无法恢复，歌曲本身不会被删除。")
        }
    }

    // MARK: - Header

    private func header(_ playlist: Playlist) -> some View {
        VStack(spacing: 18) {
            PlaylistCoverView(tracks: playlist.tracks, seed: playlist.id)
                .frame(width: 196, height: 196)
                .padding(.top, 8)

            VStack(spacing: 6) {
                Text(playlist.name)
                    .font(LXFont.display(26))
                    .foregroundStyle(LXPalette.textPrimary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)

                Text(summary(for: playlist))
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
            }
            .padding(.horizontal, 20)

            HStack(spacing: 12) {
                PrimaryButton(
                    title: "播放全部",
                    icon: "play.fill"
                ) {
                    playAll(playlist)
                }
                .opacity(playlist.tracks.isEmpty ? 0.45 : 1)
                .disabled(playlist.tracks.isEmpty)

                Button {
                    Haptic.light()
                    showPicker = true
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "plus")
                            .font(.system(size: 13, weight: .bold))
                        Text("添加歌曲")
                            .font(LXFont.body(15, weight: .semibold))
                    }
                    .foregroundStyle(LXPalette.textPrimary)
                    .padding(.horizontal, 20)
                    .frame(height: 50)
                    .background(Capsule().fill(.ultraThinMaterial))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))
                    .shadow(color: Color.black.opacity(0.07), radius: 14, x: 0, y: 8)
                }
                .buttonStyle(PressableButtonStyle())
            }
        }
    }

    private func summary(for playlist: Playlist) -> String {
        var parts = ["\(playlist.tracks.count) 首歌曲"]
        let total = playlist.tracks.compactMap { $0.duration }.reduce(0, +)
        if total > 0 {
            parts.append(total.lxSpokenDuration)
        }
        if !playlist.note.isEmpty {
            parts.append(playlist.note)
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Tracks

    private func trackList(_ playlist: Playlist) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(playlist.tracks.enumerated()), id: \.element.id) { index, track in
                TrackRow(
                    track: track,
                    context: playlist.tracks,
                    onRemoveFromPlaylist: {
                        library.remove(track, fromPlaylist: playlist.id)
                        app.showToast("已从歌单移除《\(track.title)》", icon: "minus.circle")
                    }
                )
                if index < playlist.tracks.count - 1 {
                    Divider()
                        .overlay(LXPalette.divider)
                        .padding(.leading, 64)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .lxGlass(radius: 26)
        .padding(.horizontal, 20)
    }

    private var missingView: some View {
        VStack(spacing: 14) {
            Image(systemName: "music.note.list")
                .font(.system(size: 32, weight: .semibold))
                .foregroundStyle(LXPalette.textTertiary)
            Text("歌单不存在")
                .font(LXFont.title(20))
                .foregroundStyle(LXPalette.textPrimary)
            Text("这个歌单可能已经被删除。")
                .font(LXFont.body(14))
                .foregroundStyle(LXPalette.textSecondary)
        }
        .padding(.top, 140)
    }

    private func playAll(_ playlist: Playlist) {
        guard let first = playlist.tracks.first else { return }
        Haptic.medium()
        player.play(first, in: playlist.tracks)
    }
}
