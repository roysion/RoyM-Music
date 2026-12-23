import SwiftUI
import Foundation

/// Concise editor for title/artist/album. Local edits are persisted by
/// `LibraryStore`; downloaded edits are persisted by `DownloadManager` and then
/// propagated to favourites, playlists, history and the weekly report log.
struct TrackMetadataEditSheet: View {
    enum Target {
        case local(Track)
        case downloaded(DownloadedTrack)

        var track: Track {
            switch self {
            case .local(let track):
                return track
            case .downloaded(let item):
                return item.track
            }
        }

        var isLocal: Bool {
            if case .local = self { return true }
            return false
        }
    }

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager

    let target: Target

    @State private var title: String
    @State private var artist: String
    @State private var album: String
    @State private var errorMessage: String?

    init(target: Target) {
        self.target = target
        let track = target.track
        _title = State(initialValue: track.title)
        _artist = State(initialValue: track.artist)
        _album = State(initialValue: track.album)
    }

    private var canSave: Bool {
        !title.lxTrimmed.isEmpty
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        informationCard
                        fieldsCard

                        if let errorMessage {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(LXPalette.warning)
                                Text(AppLocalization.string(errorMessage))
                                    .font(LXFont.caption(12))
                                    .foregroundStyle(LXPalette.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background {
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(LXPalette.warning.opacity(0.10))
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("保存失败：\(errorMessage)")
                        }

                        Text(target.isLocal
                            ? String(localized: "只修改应用内显示的信息，音频文件本身不会移动或重新编码。修改标题或歌手会改变歌曲的识别标识，若与现有歌曲重复将无法保存。")
                            : String(localized: "只修改下载歌曲的显示信息，离线音频和音质保持不变。修改标题或歌手会同步到收藏、歌单、历史和本周报告。"))
                            .font(LXFont.caption(11))
                            .foregroundStyle(LXPalette.textTertiary)
                            .lineSpacing(4)
                            .padding(.horizontal, 4)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
                .scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle("编辑歌曲信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") {
                        dismiss()
                    }
                    .font(LXFont.body(15))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        save()
                    }
                    .font(LXFont.body(15, weight: .semibold))
                    .disabled(!canSave)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(32)
    }

    private var informationCard: some View {
        HStack(spacing: 12) {
            ArtworkView(track: target.track, size: 44, cornerRadius: 12, shadow: false)
            VStack(alignment: .leading, spacing: 3) {
                Text(
                    target.isLocal
                        ? String(localized: "本地歌曲")
                        : String(localized: "已下载歌曲")
                )
                    .font(LXFont.body(14, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)
                Text(
                    target.isLocal
                        ? String(localized: "音频保存在 Documents/RoyMMusic/LocalMusic")
                        : String(localized: "音频保存在 Documents/RoyMMusic/Downloads")
                )
                    .font(LXFont.caption(11))
                    .foregroundStyle(LXPalette.textSecondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
        }
        .padding(14)
        .lxGlass(radius: 22)
    }

    private var fieldsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            field(
                label: "标题",
                placeholder: "歌曲标题",
                text: $title
            )
            Divider().overlay(LXPalette.divider)
            field(
                label: "歌手",
                placeholder: "未知歌手",
                text: $artist
            )
            Divider().overlay(LXPalette.divider)
            field(
                label: "专辑",
                placeholder: "未知专辑",
                text: $album
            )

            if artist.lxTrimmed.isEmpty {
                Text("留空时将使用「未知歌手」。")
                    .font(LXFont.caption(11))
                    .foregroundStyle(LXPalette.textTertiary)
            }
            if title.lxTrimmed.isEmpty {
                Text("标题不能为空。")
                    .font(LXFont.caption(11))
                    .foregroundStyle(LXPalette.warning)
            }
        }
        .padding(16)
        .lxGlass(radius: 24)
    }

    private func field(label: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(AppLocalization.string(label))
                .font(LXFont.caption(11, weight: .semibold))
                .foregroundStyle(settings.settings.accent.primary)
            TextField(AppLocalization.string(placeholder), text: text)
                .font(LXFont.body(15, weight: .medium))
                .foregroundStyle(LXPalette.textPrimary)
                .textFieldStyle(.plain)
                .accessibilityLabel(Text(AppLocalization.string(label)))
        }
    }

    private func save() {
        let newTitle = title.lxTrimmed
        guard !newTitle.isEmpty else {
            errorMessage = TrackMetadataError.emptyTitle.localizedDescription
            return
        }
        let newArtist = artist.lxTrimmed.isEmpty
            ? String(localized: "未知歌手")
            : artist.lxTrimmed
        let newAlbum = album.lxTrimmed
        let oldKey = target.track.identityKey
        let newKey = Track.identityKey(title: newTitle, artist: newArtist)

        do {
            switch target {
            case .local(let track):
                if newKey != oldKey, downloads.hasIdentityConflict(newKey, excludingOldKey: oldKey) {
                    throw TrackMetadataError.duplicateIdentity(newTitle)
                }
                try library.updateLocalTrackMetadata(
                    track,
                    title: newTitle,
                    artist: newArtist,
                    album: newAlbum
                )
            case .downloaded(let item):
                if newKey != oldKey, library.hasIdentityConflict(newKey, excludingOldKey: oldKey) {
                    throw TrackMetadataError.duplicateIdentity(newTitle)
                }
                let updated = try downloads.updateMetadata(
                    item,
                    title: newTitle,
                    artist: newArtist,
                    album: newAlbum
                )
                library.updateReferencesAfterMetadataChange(from: oldKey, to: updated.track)
            }
            errorMessage = nil
            Haptic.success()
            app.showToast(
                String(localized: "已更新《\(newTitle)》的信息"),
                icon: "pencil"
            )
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
