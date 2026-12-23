import SwiftUI
import Foundation

/// Storage overview and maintenance for downloaded and imported local music.
///
/// Removing an item deletes its audio file only (library references remain, as
/// in the downloads list). "Clean stale files" removes only files that are not
/// referenced by any download record, local track, favourite, playlist, history
/// entry or active transfer; duplicate backup files under `DuplicateBackup` are
/// outside the cleaned directories and are never touched.
struct StorageManagementView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager

    @State private var pendingDeletion: StorageEntry?
    @State private var pendingClearAll: StorageClearScope?
    @State private var showCleanupConfirm = false
    @State private var lastCleanup: StorageCleanupSummary?
    @State private var showAllEntries = false
    @State private var snapshotCache = StorageSnapshotCache()

    private let largestFileLimit = 8

    var body: some View {
        let snapshot = snapshotCache.resolve(
            items: downloads.items,
            localTracks: library.localTracks
        )
        return content(snapshot)
    }

    private func content(_ snapshot: StorageSnapshot) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                summaryCard(snapshot)
                largestFilesCard(snapshot)
                cleanupCard
                clearAllCard(snapshot)

                Text("失效文件清理只会删除下载与本地音乐目录中不再被任何记录引用的音频 / 封面文件，以及没有对应下载任务的续传数据。正在播放、已收藏、已加入歌单或出现在播放历史中的文件会被保留；重复歌曲的备份文件位于 Documents/RoyMMusic/DuplicateBackup，不在清理范围内。")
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
        .background(Color.clear)
        .navigationTitle("存储管理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .confirmationDialog(
            "删除文件？",
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let entry = pendingDeletion {
                    delete(entry)
                }
                pendingDeletion = nil
            }
            Button("取消", role: .cancel) {
                pendingDeletion = nil
            }
        } message: {
            if let entry = pendingDeletion {
                Text(entry.kindLabel == String(localized: "已下载")
                    ? String(localized: "将删除《\(entry.track.title)》的离线音频文件。收藏和歌单引用不会被移除，之后可能需要重新下载。")
                    : String(localized: "将删除《\(entry.track.title)》的本地音频文件，并从收藏、历史和歌单中移除这首歌。此操作不可恢复。"))
            }
        }
        .confirmationDialog(
            clearAllTitle,
            isPresented: Binding(
                get: { pendingClearAll != nil },
                set: { if !$0 { pendingClearAll = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("清空", role: .destructive) {
                if let scope = pendingClearAll {
                    clearAll(scope)
                }
                pendingClearAll = nil
            }
            Button("取消", role: .cancel) {
                pendingClearAll = nil
            }
        } message: {
            Text(clearAllMessage)
        }
        .alert("清理失效文件？", isPresented: $showCleanupConfirm) {
            Button("清理", role: .destructive) {
                performCleanup()
            }
            Button("取消", role: .cancel) {}
        } message: {
            let preview = cleanupPreview
            Text("将删除 \(preview.totalCount) 个不再被引用的文件，约 \(preview.totalBytes.lxByteCount)，其中续传数据 \(preview.resumeFileCount) 个。仍被收藏、歌单、历史、下载列表或当前任务引用的文件不会删除。")
        }
    }

    // MARK: - Totals

    private var cleanupPreview: StorageCleanupSummary {
        let referenced = library.allReferencedFileNames
        return downloads.cleanupPreview(referencedFileNames: referenced)
            + library.cleanupPreview(referencedFileNames: referenced)
    }

    // MARK: - Sections

    private func summaryCard(_ snapshot: StorageSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                SourceIcon(symbol: "internaldrive.fill", tint: settings.settings.accent.primary, size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text("已用存储")
                        .font(LXFont.caption(12))
                        .foregroundStyle(LXPalette.textSecondary)
                    Text((snapshot.downloadBytes + snapshot.localBytes).lxByteCount)
                        .font(LXFont.title(24))
                        .foregroundStyle(LXPalette.textPrimary)
                        .monospacedDigit()
                }
                Spacer(minLength: 4)
            }

            Divider().overlay(LXPalette.divider)

            HStack(alignment: .top, spacing: 8) {
                statColumn(
                    title: "离线下载",
                    value: String(localized: "\(downloads.items.count) 首"),
                    detail: snapshot.downloadBytes.lxByteCount
                )
                statColumn(
                    title: "本地音乐",
                    value: String(localized: "\(library.localTracks.count) 首"),
                    detail: snapshot.localBytes.lxByteCount
                )
                statColumn(
                    title: "待处理任务",
                    value: String(localized: "\(downloads.transfers.count) 个"),
                    detail: "进行中 / 暂停 / 失败"
                )
            }

            if snapshot.missingDownloadCount > 0 || snapshot.missingLocalCount > 0 {
                Divider().overlay(LXPalette.divider)
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LXPalette.warning)
                    Text("有 \(snapshot.missingDownloadCount) 首下载、\(snapshot.missingLocalCount) 首本地歌曲的音频文件缺失。可以删除对应记录，或重新下载 / 导入。")
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(16)
        .lxGlass(radius: 24)
    }

    private func statColumn(title: String, value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(AppLocalization.string(value))
                .font(LXFont.body(15, weight: .semibold))
                .foregroundStyle(LXPalette.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(AppLocalization.string(title))
                .font(LXFont.caption(11))
                .foregroundStyle(LXPalette.textSecondary)
            Text(AppLocalization.string(detail))
                .font(LXFont.caption(10))
                .foregroundStyle(LXPalette.textTertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func largestFilesCard(_ snapshot: StorageSnapshot) -> some View {
        let entries = snapshot.entries
        let largestEntries = Array(entries.prefix(largestFileLimit))
        let visibleEntries = showAllEntries ? entries : largestEntries
        return LazyVStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("最大文件")
                        .font(LXFont.title(18))
                        .foregroundStyle(LXPalette.textPrimary)
                    Text(
                        entries.count > largestFileLimit && !showAllEntries
                            ? String(
                                localized: "按文件大小显示前 \(largestFileLimit) 个（共 \(entries.count) 个文件）"
                            )
                            : String(localized: "共 \(entries.count) 个文件，按大小排序")
                    )
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.textTertiary)
                }
                Spacer()
            }

            if entries.isEmpty {
                Text("还没有下载或本地音乐文件。")
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
                    .padding(.vertical, 8)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(visibleEntries.enumerated()), id: \.element.id) { index, entry in
                        entryRow(entry)
                        if index < visibleEntries.count - 1 {
                            Divider()
                                .overlay(LXPalette.divider)
                                .padding(.leading, 58)
                        }
                    }
                }

                if entries.count > largestFileLimit {
                    Button {
                        Haptic.light()
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showAllEntries.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(
                                showAllEntries
                                    ? String(localized: "只显示最大的 \(largestFileLimit) 个")
                                    : String(localized: "显示全部 \(entries.count) 个文件")
                            )
                                .font(LXFont.caption(12, weight: .semibold))
                            Image(systemName: showAllEntries ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9, weight: .bold))
                        }
                        .foregroundStyle(settings.settings.accent.primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                .accessibilityLabel(
                    showAllEntries
                        ? String(localized: "只显示最大的文件")
                        : String(localized: "显示全部文件")
                )
                }
            }
        }
        .padding(16)
        .lxGlass(radius: 24)
        .accessibilityElement(children: .contain)
    }

    private func entryRow(_ entry: StorageEntry) -> some View {
        HStack(spacing: 8) {
            ArtworkView(track: entry.track, size: 46, cornerRadius: 12, shadow: false)

            VStack(alignment: .leading, spacing: 3) {
                Text(entry.track.title)
                    .font(LXFont.body(14, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)
                    .lineLimit(1)
                Text("\(entry.track.artist) · \(AppLocalization.string(entry.kindLabel))")
                    .font(LXFont.caption(11))
                    .foregroundStyle(LXPalette.textSecondary)
                    .lineLimit(1)
                Text(
                    entry.exists
                        ? entry.size.lxByteCount
                        : String(localized: "文件缺失")
                )
                    .font(LXFont.caption(10))
                    .foregroundStyle(entry.exists ? LXPalette.textTertiary : LXPalette.warning)
            }
            Spacer(minLength: 4)

            Button(role: .destructive) {
                pendingDeletion = entry
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(LXPalette.danger)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("删除《\(entry.track.title)》的文件")
        }
        .padding(.vertical, 7)
    }

    private var cleanupCard: some View {
        let preview = cleanupPreview
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                SourceIcon(symbol: "sparkles", tint: LXPalette.warning, size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text("清理失效文件")
                        .font(LXFont.body(15, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                    Text(
                        preview.isEmpty
                            ? String(localized: "没有发现不再被引用的文件或失效续传数据。")
                            : String(
                                localized: "发现 \(preview.totalCount) 个可清理文件，约 \(preview.totalBytes.lxByteCount)"
                            )
                    )
                        .font(LXFont.caption(12))
                        .foregroundStyle(LXPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
            }

            if preview.resumeFileCount > 0 {
                Text("其中包含 \(preview.resumeFileCount) 个失效续传文件（约 \(preview.resumeBytes.lxByteCount)）。")
                    .font(LXFont.caption(11))
                    .foregroundStyle(LXPalette.textTertiary)
            }

            Button {
                Haptic.light()
                showCleanupConfirm = true
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 12, weight: .bold))
                    Text(
                        preview.isEmpty
                            ? String(localized: "没有可清理的文件")
                            : String(localized: "清理失效文件")
                    )
                        .font(LXFont.body(14, weight: .semibold))
                }
                .foregroundStyle(LXPalette.textPrimary)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(Capsule().fill(LXPalette.card.opacity(0.72)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8))
                .opacity(preview.isEmpty ? 0.5 : 1)
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(preview.isEmpty)
            .accessibilityLabel("清理失效文件")

            if let lastCleanup {
                Divider().overlay(LXPalette.divider)
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LXPalette.success)
                    Text(
                        lastCleanup.isEmpty
                            ? String(localized: "没有需要清理的文件。")
                            : String(
                                localized: "已清理 \(lastCleanup.totalCount) 个文件，释放约 \(lastCleanup.totalBytes.lxByteCount)。"
                            )
                    )
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(16)
        .lxGlass(radius: 24)
    }

    private func clearAllCard(_ snapshot: StorageSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("清空")
                .font(LXFont.title(18))
                .foregroundStyle(LXPalette.textPrimary)
            Text("清空会立即删除对应音频文件，无法恢复。请确认已备份需要保留的内容。")
                .font(LXFont.caption(12))
                .foregroundStyle(LXPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            destructiveButton(
                title: String(
                    localized: "清空全部下载（\(downloads.items.count) 首，\(snapshot.downloadBytes.lxByteCount)）"
                ),
                icon: "arrow.down.circle",
                disabled: downloads.items.isEmpty && downloads.transfers.isEmpty
            ) {
                pendingClearAll = .downloads
            }

            destructiveButton(
                title: String(
                    localized: "清空全部本地音乐（\(library.localTracks.count) 首，\(snapshot.localBytes.lxByteCount)）"
                ),
                icon: "folder",
                disabled: library.localTracks.isEmpty
            ) {
                pendingClearAll = .local
            }
        }
        .padding(16)
        .lxGlass(radius: 24)
    }

    private func destructiveButton(
        title: String,
        icon: String,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(role: .destructive) {
            Haptic.light()
            action()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                Text(AppLocalization.string(title))
                    .font(LXFont.caption(12, weight: .semibold))
                    .lineLimit(2)
                Spacer(minLength: 4)
            }
            .foregroundStyle(LXPalette.danger)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(LXPalette.danger.opacity(0.08))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(LXPalette.danger.opacity(0.20), lineWidth: 0.8)
            }
            .opacity(disabled ? 0.45 : 1)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(Text(AppLocalization.string(title)))
    }

    // MARK: - Actions

    private var clearAllTitle: String {
        switch pendingClearAll {
        case .downloads: return String(localized: "清空全部下载？")
        case .local: return String(localized: "清空全部本地音乐？")
        case .none: return String(localized: "清空？")
        }
    }

    private var clearAllMessage: String {
        switch pendingClearAll {
        case .downloads:
            return String(
                localized: "将删除全部离线音频、停止进行中的下载并清除续传数据；收藏和歌单引用会保留，但对应歌曲将无法离线播放。"
            )
        case .local:
            return String(
                localized: "将删除全部本地音频文件，并从收藏、历史和歌单中移除这些本地歌曲。已下载的在线歌曲不受影响。"
            )
        case .none:
            return ""
        }
    }

    private func delete(_ entry: StorageEntry) {
        switch entry.source {
        case .download(let item):
            downloads.delete(item)
            app.showToast(
                String(localized: "已删除《\(entry.track.title)》的离线文件"),
                icon: "trash"
            )
        case .local(let track):
            library.deleteLocalTrack(track)
            app.showToast(
                String(localized: "已删除《\(entry.track.title)》的本地文件"),
                icon: "trash"
            )
        }
    }

    private func clearAll(_ scope: StorageClearScope) {
        switch scope {
        case .downloads:
            downloads.clearAllDownloads()
            app.showToast(String(localized: "已清空全部下载"), icon: "trash")
        case .local:
            library.deleteAllLocalTracks()
            app.showToast(String(localized: "已清空全部本地音乐"), icon: "trash")
        }
    }

    private func performCleanup() {
        let referenced = library.allReferencedFileNames
        let downloadSummary = downloads.cleanupStaleFiles(referencedFileNames: referenced)
        let localSummary = library.cleanupStaleLocalFiles(referencedFileNames: referenced)
        let summary = downloadSummary + localSummary
        lastCleanup = summary
        if summary.isEmpty {
            app.showToast(String(localized: "没有可清理的文件"), icon: "sparkles")
        } else {
            Haptic.success()
            app.showToast(
                String(
                    localized: "已清理 \(summary.totalCount) 个文件，释放 \(summary.totalBytes.lxByteCount)"
                ),
                icon: "sparkles"
            )
        }
    }
}

private struct StorageSnapshot {
    let entries: [StorageEntry]
    let downloadBytes: Int64
    let localBytes: Int64
    let missingDownloadCount: Int
    let missingLocalCount: Int
}

private struct StorageSnapshotKey: Equatable {
    let downloadItems: [String]
    let localTracks: [String]
}

/// Memoizes the file-system scan behind the storage page. `DownloadManager`
/// publishes transfer progress many times per second; without this cache every
/// progress tick would rebuild and sort every entry and stat every file again.
private final class StorageSnapshotCache {
    private var key: StorageSnapshotKey?
    private var cached = StorageSnapshot(
        entries: [],
        downloadBytes: 0,
        localBytes: 0,
        missingDownloadCount: 0,
        missingLocalCount: 0
    )

    func resolve(items: [DownloadedTrack], localTracks: [Track]) -> StorageSnapshot {
        let newKey = StorageSnapshotKey(
            downloadItems: items.map {
                "\($0.id)|\($0.fileName)|\($0.fileSize)|\($0.track.title)|\($0.track.artist)|\($0.track.album)"
            },
            localTracks: localTracks.map {
                "\($0.id)|\($0.resource ?? "")|\($0.title)|\($0.artist)|\($0.album)"
            }
        )
        if key == newKey { return cached }

        var entries: [StorageEntry] = []
        entries.reserveCapacity(items.count + localTracks.count)
        var downloadBytes: Int64 = 0
        var localBytes: Int64 = 0
        var missingDownloadCount = 0
        var missingLocalCount = 0

        for item in items {
            let url = DiskStore.downloadsDirectory.appendingPathComponent(item.fileName)
            let size = StorageMaintenance.fileSize(at: url)
            downloadBytes += size
            if !FileManager.default.fileExists(atPath: url.path) {
                missingDownloadCount += 1
            }
            entries.append(
                StorageEntry(
                    id: "download::\(item.id)",
                    track: item.track,
                    source: .download(item),
                    fileURL: url,
                    size: size
                )
            )
        }

        for track in localTracks {
            let url = track.resource.map {
                DiskStore.localMusicDirectory.appendingPathComponent($0)
            } ?? DiskStore.localMusicDirectory
            let size = StorageMaintenance.fileSize(at: url)
            localBytes += size
            if track.resource?.isEmpty != false
                || !FileManager.default.fileExists(atPath: url.path) {
                missingLocalCount += 1
            }
            entries.append(
                StorageEntry(
                    id: "local::\(track.id)",
                    track: track,
                    source: .local(track),
                    fileURL: url,
                    size: size
                )
            )
        }

        entries.sort { left, right in
            if left.size != right.size { return left.size > right.size }
            return left.track.title.lxFolded < right.track.title.lxFolded
        }

        let snapshot = StorageSnapshot(
            entries: entries,
            downloadBytes: downloadBytes,
            localBytes: localBytes,
            missingDownloadCount: missingDownloadCount,
            missingLocalCount: missingLocalCount
        )
        key = newKey
        cached = snapshot
        return snapshot
    }
}

private enum StorageClearScope {
    case downloads
    case local
}

private struct StorageEntry: Identifiable {
    enum Source {
        case download(DownloadedTrack)
        case local(Track)
    }

    let id: String
    let track: Track
    let source: Source
    let fileURL: URL
    let size: Int64

    var kindLabel: String {
        switch source {
        case .download: return String(localized: "已下载")
        case .local: return String(localized: "本地音乐")
        }
    }

    var exists: Bool {
        switch source {
        case .download:
            return FileManager.default.fileExists(atPath: fileURL.path)
        case .local(let track):
            guard let resource = track.resource, !resource.isEmpty else { return false }
            return FileManager.default.fileExists(
                atPath: DiskStore.localMusicDirectory.appendingPathComponent(resource).path
            )
        }
    }
}
