import SwiftUI
import Foundation
import UniformTypeIdentifiers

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
    @State private var showBatchDownload = false
    @State private var exportDocument: PlaylistExportFileDocument?
    @State private var exportContentType: UTType = .json
    @State private var exportFilename = "歌单"
    @State private var showExporter = false

    private var playlist: Playlist? {
        library.playlist(withID: playlistID)
    }

    var body: some View {
        ZStack {
            ScrollView {
                if let playlist {
                    LazyVStack(spacing: 24) {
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
                        Button {
                            showBatchDownload = true
                        } label: {
                            Label("批量下载…", systemImage: "arrow.down.circle")
                        }
                        Divider()
                        Button {
                            startExport(playlist, format: .m3u)
                        } label: {
                            Label("导出 M3U", systemImage: "doc.text")
                        }
                        Button {
                            startExport(playlist, format: .json)
                        } label: {
                            Label("导出 JSON", systemImage: "curlybraces")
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
        .sheet(isPresented: $showBatchDownload) {
            if let playlist {
                BatchDownloadView(title: playlist.name, tracks: playlist.tracks)
            }
        }
        .fileExporter(
            isPresented: $showExporter,
            document: exportDocument,
            contentType: exportContentType,
            defaultFilename: exportFilename
        ) { result in
            handleExport(result)
        }
        .alert("重命名歌单", isPresented: $showRename) {
            TextField("歌单名称", text: $newName)
            Button("取消", role: .cancel) {}
            Button("保存") {
                if library.renamePlaylist(id: playlistID, to: newName) {
                    app.showToast(String(localized: "已重命名歌单"))
                } else {
                    app.showToast(
                        String(localized: "请输入歌单名称"),
                        icon: "exclamationmark.triangle.fill"
                    )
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
                    app.showToast(
                        String(localized: "已删除歌单「\(playlist.name)」"),
                        icon: "trash"
                    )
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
                    .background(Capsule().fill(LXPalette.card.opacity(0.72)))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))
                    .shadow(color: Color.black.opacity(0.07), radius: 14, x: 0, y: 8)
                }
                .buttonStyle(PressableButtonStyle())
            }
        }
    }

    private func summary(for playlist: Playlist) -> String {
        var parts = [String(localized: "\(playlist.tracks.count) 首歌曲")]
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
        LazyVStack(spacing: 0) {
            ForEach(Array(playlist.tracks.enumerated()), id: \.element.id) { index, track in
                TrackRow(
                    track: track,
                    context: playlist.tracks,
                    onRemoveFromPlaylist: {
                        library.remove(track, fromPlaylist: playlist.id)
                        app.showToast(
                            String(localized: "已从歌单移除《\(track.title)》"),
                            icon: "minus.circle"
                        )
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

    // MARK: - Export

    private func startExport(_ playlist: Playlist, format: PlaylistExportFormat) {
        let data: Data?
        let contentType: UTType
        switch format {
        case .m3u:
            data = PlaylistTransferCodec.m3u(for: playlist).data(using: .utf8)
            contentType = UTType(filenameExtension: "m3u", conformingTo: .plainText) ?? .plainText
        case .json:
            data = PlaylistTransferCodec.jsonData(for: playlist)
            contentType = .json
        }
        guard let data else {
            app.showToast(
                String(localized: "导出失败：无法生成文件内容"),
                icon: "exclamationmark.triangle.fill"
            )
            return
        }
        Haptic.light()
        exportContentType = contentType
        exportFilename = safeExportName(playlist.name)
        exportDocument = PlaylistExportFileDocument(data: data)
        showExporter = true
    }

    private func safeExportName(_ name: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        let cleaned = name.components(separatedBy: forbidden).joined(separator: "-").lxTrimmed
        let fallback = cleaned.isEmpty ? String(localized: "歌单") : cleaned
        return String(fallback.prefix(60))
    }

    private func handleExport(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            Haptic.success()
            app.showToast(
                String(localized: "已导出「\(url.lastPathComponent)」"),
                icon: "square.and.arrow.up"
            )
        case .failure(let error):
            if (error as NSError).code == NSUserCancelledError { return }
            app.showToast(
                String(localized: "导出失败：\(error.localizedDescription)"),
                icon: "exclamationmark.triangle.fill"
            )
        }
    }
}

private enum PlaylistExportFormat {
    case m3u
    case json
}

/// Minimal `FileDocument` wrapper used by `fileExporter` for M3U/JSON playlist
/// files. The bytes are prepared by `PlaylistTransferCodec`.
struct PlaylistExportFileDocument: FileDocument {
    private static let m3uType = UTType(filenameExtension: "m3u", conformingTo: .plainText) ?? .plainText

    static var readableContentTypes: [UTType] { [.json, .plainText, m3uType] }
    static var writableContentTypes: [UTType] { [.json, .plainText, m3uType] }

    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
