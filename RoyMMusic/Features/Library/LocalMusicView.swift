import SwiftUI
import UniformTypeIdentifiers

struct LocalMusicView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var library: LibraryStore

    @State private var showImporter = false
    @State private var editingTrack: Track?

    var body: some View {
        ZStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    infoCard

                    if library.localTracks.isEmpty {
                        EmptyStateView(
                            icon: "folder",
                            title: "还没有本地音乐",
                            message: "从「文件」选择音频，导入后无需网络也能播放。支持 mp3、m4a、flac、wav 等常见格式。",
                            actionTitle: "从文件导入",
                            action: { showImporter = true }
                        )
                    } else {
                        Text("\(library.localTracks.count) 首本地歌曲")
                            .font(LXFont.title(18))
                            .foregroundStyle(LXPalette.textPrimary)
                            .padding(.horizontal, 4)

                        LazyVStack(spacing: 0) {
                            ForEach(Array(library.localTracks.enumerated()), id: \.element.id) { index, track in
                                HStack(spacing: 2) {
                                    TrackRow(
                                        track: track,
                                        context: library.localTracks,
                                        onDeleteLocal: {
                                            library.deleteLocalTrack(track)
                                            app.showToast(
                                                String(localized: "已移除《\(track.title)》"),
                                                icon: "trash"
                                            )
                                        }
                                    )

                                    Button {
                                        Haptic.light()
                                        editingTrack = track
                                    } label: {
                                        Image(systemName: "pencil")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(LXPalette.textTertiary)
                                            .frame(width: 34, height: 34)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("编辑《\(track.title)》的信息")
                                }
                                if index < library.localTracks.count - 1 {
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
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
            .background(Color.clear)

            if library.isImporting {
                Color.black.opacity(0.22)
                    .ignoresSafeArea()

                VStack(spacing: 12) {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(1.1)
                    Text("正在导入音频…")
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
        .navigationTitle("本地音乐")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Haptic.light()
                    showImporter = true
                } label: {
                    Label("导入", systemImage: "plus")
                        .font(LXFont.body(14, weight: .semibold))
                }
                .disabled(library.isImporting)
            }
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.audio],
            allowsMultipleSelection: true
        ) { result in
            handleImport(result)
        }
        .sheet(item: $editingTrack) { track in
            TrackMetadataEditSheet(target: .local(track))
        }
    }

    private var infoCard: some View {
        HStack(spacing: 14) {
            SourceIcon(symbol: "folder.fill", tint: Color(hex: "#38BDF8"), size: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text("只保存在这台设备上")
                    .font(LXFont.body(15, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)
                Text("音频会复制到应用文档目录，不上传到任何服务器。")
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
        }
        .padding(16)
        .lxGlass(radius: 24)
    }

    private func handleImport(_ result: Result<[URL], Error>) {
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
                let summary = await library.importLocal(urls: urls)
                if summary.added > 0 {
                    if summary.failures.isEmpty {
                        Haptic.success()
                        app.showToast(
                            String(localized: "已导入 \(summary.added) 首本地歌曲"),
                            icon: "folder.fill"
                        )
                    } else {
                        app.showToast(
                            String(
                                localized: "已导入 \(summary.added) 首，另有 \(summary.failures.count) 首失败"
                            ),
                            icon: "exclamationmark.triangle.fill"
                        )
                    }
                } else if let firstFailure = summary.failures.first {
                    app.showToast(
                        String(localized: "导入失败：\(firstFailure)"),
                        icon: "exclamationmark.triangle.fill"
                    )
                }
            }
        }
    }
}
