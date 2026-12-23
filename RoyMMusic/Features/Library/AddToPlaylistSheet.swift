import SwiftUI

struct AddToPlaylistSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var library: LibraryStore

    let track: Track

    @State private var newPlaylistName = ""

    var body: some View {
        let containingPlaylistIDs = Set(
            library.playlists.filter { playlist in
                playlist.tracks.contains { $0.identityKey == track.identityKey }
            }.map(\.id)
        )
        return NavigationStack {
            ZStack {
                AuroraBackground()

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        trackSummary

                        if library.playlists.isEmpty {
                            Text("还没有歌单，在下方新建一个吧。")
                                .font(LXFont.caption(12))
                                .foregroundStyle(LXPalette.textSecondary)
                                .padding(.horizontal, 4)
                        } else {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(library.playlists.enumerated()), id: \.element.id) { index, playlist in
                                    playlistRow(
                                        playlist,
                                        contains: containingPlaylistIDs.contains(playlist.id)
                                    )
                                    if index < library.playlists.count - 1 {
                                        Divider()
                                            .overlay(LXPalette.divider)
                                            .padding(.leading, 66)
                                    }
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .lxGlass(radius: 26)
                        }

                        newPlaylistField
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
                .scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle("添加到歌单")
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

    private var trackSummary: some View {
        HStack(spacing: 12) {
            ArtworkView(track: track, size: 52, cornerRadius: 15, shadow: false)
            VStack(alignment: .leading, spacing: 4) {
                Text(track.title)
                    .font(LXFont.body(15, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)
                    .lineLimit(1)
                Text(track.artist)
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
                    .lineLimit(1)
            }
            Spacer()
        }
        .padding(14)
        .lxGlass(radius: 24)
    }

    private func playlistRow(_ playlist: Playlist, contains: Bool) -> some View {
        Button {
            guard !contains else { return }
            Haptic.medium()
            library.add(track, toPlaylist: playlist.id)
        } label: {
            HStack(spacing: 12) {
                PlaylistCoverView(tracks: playlist.tracks, seed: playlist.id)
                    .frame(width: 46, height: 46)

                VStack(alignment: .leading, spacing: 4) {
                    Text(playlist.name)
                        .font(LXFont.body(14, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                        .lineLimit(1)
                    Text("\(playlist.tracks.count) 首歌曲")
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.textSecondary)
                }

                Spacer(minLength: 4)

                Image(systemName: contains ? "checkmark.circle.fill" : "plus.circle")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(contains ? settings.settings.accent.primary : LXPalette.textTertiary)
                    .contentTransition(.symbolEffect(.replace))
            }
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(contains)
        .accessibilityLabel(
            contains
                ? String(localized: "已添加到 \(playlist.name)")
                : String(localized: "添加到 \(playlist.name)")
        )
    }

    private var newPlaylistField: some View {
        HStack(spacing: 10) {
            Image(systemName: "plus.circle.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(settings.settings.accent.primary)

            TextField("新建歌单并添加", text: $newPlaylistName)
                .font(LXFont.body(15))
                .foregroundStyle(LXPalette.textPrimary)
                .submitLabel(.done)
                .autocorrectionDisabled()
                .onSubmit { createPlaylistAndAdd() }

            Button {
                createPlaylistAndAdd()
            } label: {
                Text("创建")
                    .font(LXFont.caption(12, weight: .semibold))
                    .foregroundStyle(newPlaylistName.lxTrimmed.isEmpty ? LXPalette.textTertiary : settings.settings.accent.primary)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(
                        Capsule().fill(
                            (newPlaylistName.lxTrimmed.isEmpty ? LXPalette.textTertiary : settings.settings.accent.primary)
                                .opacity(0.14)
                        )
                    )
            }
            .buttonStyle(.plain)
            .disabled(newPlaylistName.lxTrimmed.isEmpty)
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
        .background {
            Capsule()
                .fill(LXPalette.card.opacity(0.72))
                .overlay(Capsule().fill(LXPalette.card.opacity(0.30)))
        }
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))
        .shadow(color: Color.black.opacity(0.07), radius: 14, x: 0, y: 8)
    }

    private func createPlaylistAndAdd() {
        guard let playlist = library.createPlaylist(named: newPlaylistName) else {
            app.showToast(
                String(localized: "请输入歌单名称"),
                icon: "exclamationmark.triangle.fill"
            )
            return
        }
        library.add(track, toPlaylist: playlist.id)
        Haptic.success()
        app.showToast(
            String(localized: "已创建歌单「\(playlist.name)」并添加歌曲"),
            icon: "music.note.list"
        )
        newPlaylistName = ""
    }
}
