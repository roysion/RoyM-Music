import SwiftUI
import Foundation

/// UI entry point for LibraryStore's duplicate detection and safe merge. Local
/// duplicate audio files are moved into Documents/RoyMMusic/DuplicateBackup
/// rather than deleted; downloads are managed by DownloadManager and never
/// removed here.
struct DuplicateCleanupView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager

    @State private var groups: [DuplicateSongGroup] = []
    @State private var report: DuplicateMergeReport?
    @State private var showMergeConfirm = false
    @State private var didLoad = false

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        introCard

                        if let report {
                            reportCard(report)
                        }

                        if groups.isEmpty {
                            EmptyStateView(
                                icon: "checkmark.circle",
                                title: "没有发现重复歌曲",
                                message: "本地音乐、下载、收藏与各歌单中都没有识别出重复项。重复歌曲按「标题 + 歌手」匹配。"
                            )
                            .padding(.top, 12)
                        } else {
                            HStack(alignment: .firstTextBaseline) {
                                Text("发现 \(groups.count) 组重复")
                                    .font(LXFont.title(18))
                                    .foregroundStyle(LXPalette.textPrimary)
                                Spacer()
                                Text("仅合并记录，文件保留")
                                    .font(LXFont.caption(11))
                                    .foregroundStyle(LXPalette.textTertiary)
                            }

                            LazyVStack(spacing: 0) {
                                ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                                    groupRow(group)
                                    if index < groups.count - 1 {
                                        Divider()
                                            .overlay(LXPalette.divider)
                                            .padding(.leading, 14)
                                    }
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 4)
                            .lxGlass(radius: 24)

                            Button {
                                Haptic.medium()
                                showMergeConfirm = true
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "square.on.square")
                                        .font(.system(size: 13, weight: .bold))
                                    Text("合并 \(groups.count) 组重复歌曲")
                                        .font(LXFont.body(15, weight: .semibold))
                                }
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 50)
                                .background(Capsule().fill(settings.settings.accent.gradient))
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))
                                .shadow(color: settings.settings.accent.primary.opacity(0.30), radius: 14, x: 0, y: 7)
                            }
                            .buttonStyle(PressableButtonStyle())
                            .accessibilityLabel("合并 \(groups.count) 组重复歌曲")
                        }

                        Text("合并规则：每首歌保留一份记录；重复的本地音频文件会移动到 Documents/RoyMMusic/DuplicateBackup，绝不删除；下载文件由下载管理负责，本页不会删除下载。收藏、歌单、历史和本周报告中的同一首歌会更新为保留歌曲的信息。")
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
            .navigationTitle("清理重复歌曲")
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
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .onAppear {
            guard !didLoad else { return }
            didLoad = true
            refresh()
        }
        .confirmationDialog(
            "合并重复歌曲？",
            isPresented: $showMergeConfirm,
            titleVisibility: .visible
        ) {
            Button("合并") {
                merge()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将整合同一「标题 + 歌手」的重复记录。重复的本地文件会移入 DuplicateBackup 备份目录，而不是被删除；下载文件保持不动。")
        }
    }

    private var introCard: some View {
        HStack(spacing: 12) {
            SourceIcon(symbol: "square.on.square", tint: settings.settings.accent.primary, size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text("按标题 + 歌手查找重复")
                    .font(LXFont.body(15, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)
                Text("检查本地音乐、已下载歌曲、收藏与各歌单中的重复项。")
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
        }
        .padding(16)
        .lxGlass(radius: 24)
    }

    private func groupRow(_ group: DuplicateSongGroup) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(group.title)
                        .font(LXFont.body(15, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                        .lineLimit(1)
                    Text(group.artist + (group.album.isEmpty ? "" : " · \(group.album)"))
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if !group.duplicateSummary.isEmpty {
                    Text(group.duplicateSummary)
                        .font(LXFont.caption(10, weight: .semibold))
                        .foregroundStyle(settings.settings.accent.primary)
                        .multilineTextAlignment(.trailing)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if group.hasUnresolvedDownloadDuplicates {
                Text("下载列表中仍有 \(group.downloadedCount) 条同一首歌的记录；下载音频不会被本页自动删除，请在下载管理中处理。")
                    .font(LXFont.caption(10))
                    .foregroundStyle(LXPalette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(group.title)，\(group.artist)，\(group.duplicateSummary)")
    }

    private func reportCard(_ report: DuplicateMergeReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: report.hasChanges ? "checkmark.circle.fill" : "info.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(report.hasChanges ? LXPalette.success : LXPalette.warning)
                Text("上次合并结果")
                    .font(LXFont.body(14, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)
                Spacer()
            }

            Text(reportSummary(report))
                .font(LXFont.caption(12))
                .foregroundStyle(LXPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if !report.failures.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(report.failures.indices, id: \.self) { index in
                        Text(report.failures[index])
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
                .fill((report.hasChanges ? LXPalette.success : LXPalette.warning).opacity(0.08))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder((report.hasChanges ? LXPalette.success : LXPalette.warning).opacity(0.20), lineWidth: 0.8)
        }
        .accessibilityElement(children: .combine)
    }

    private func reportSummary(_ report: DuplicateMergeReport) -> String {
        var parts: [String] = []
        if report.groupCount > 0 {
            parts.append(
                String(localized: "已处理 \(report.changedGroups)/\(report.groupCount) 组")
            )
        }
        if report.localRecordsRemoved > 0 {
            parts.append(String(localized: "合并本地记录 \(report.localRecordsRemoved) 条"))
        }
        if report.archivedFiles > 0 {
            parts.append(
                String(
                    localized: "归档本地文件 \(report.archivedFiles) 个（\(report.archivedBytes.lxByteCount)）"
                )
            )
        }
        if report.missingLocalFiles > 0 {
            parts.append(
                String(localized: "移除缺失文件的记录 \(report.missingLocalFiles) 条")
            )
        }
        if report.favoriteDuplicatesRemoved > 0 {
            parts.append(
                String(localized: "移除收藏重复 \(report.favoriteDuplicatesRemoved) 条")
            )
        }
        if report.playlistDuplicatesRemoved > 0 {
            parts.append(
                String(localized: "移除歌单重复 \(report.playlistDuplicatesRemoved) 条")
            )
        }
        if report.referencesUpdated > 0 {
            parts.append(String(localized: "更新引用信息 \(report.referencesUpdated) 处"))
        }
        if !report.failures.isEmpty {
            parts.append(String(localized: "失败 \(report.failures.count) 项"))
        }
        if !report.hasChanges {
            parts.append(
                String(localized: "没有可自动合并的变化；仍存在的重复可能来自下载列表，请在下载管理中处理。")
            )
        }
        return parts.joined(separator: " · ")
    }

    private func refresh() {
        groups = library.duplicateSongGroups(downloadedTracks: downloads.items.map(\.track))
    }

    private func merge() {
        let outcome = library.mergeDuplicateSongs(downloadedTracks: downloads.items.map(\.track))
        report = outcome
        refresh()
        if outcome.hasChanges {
            Haptic.success()
            app.showToast(
                String(localized: "已合并 \(outcome.changedGroups) 组重复歌曲，本地文件已归档保留"),
                icon: "square.on.square"
            )
        } else {
            app.showToast(String(localized: "没有可自动合并的变化"), icon: "info.circle")
        }
    }
}
