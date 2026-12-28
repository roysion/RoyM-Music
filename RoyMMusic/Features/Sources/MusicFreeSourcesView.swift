import SwiftUI
import Foundation
import UIKit
import UniformTypeIdentifiers

/// Visual identity for MusicFree sources, shared with `SourcesView`.
enum MusicFreeBrand {
    static let tint = Color(hex: "#AF52DE")
    static let symbol = "puzzlepiece.extension"
}

struct MusicFreeSourcesView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var musicFreeSources: MusicFreeSourceManager

    @State private var showImport = false
    @State private var pendingDeletion: MusicFreeSourceItem?
    @State private var isSelecting = false
    @State private var selectedIDs: Set<UUID> = []
    @State private var showBatchDeleteConfirm = false

    var body: some View {
        ZStack {
            AuroraBackground()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    introCard

                    if musicFreeSources.items.isEmpty {
                        EmptyStateView(
                            icon: MusicFreeBrand.symbol,
                            title: "还没有 MusicFree 音源",
                            message: "导入 MusicFree 订阅或单个插件后，应用会像使用内置音源一样搜索歌曲，并由插件在本地解析播放地址。",
                            actionTitle: "导入 MusicFree 音源",
                            action: { showImport = true }
                        )
                    } else {
                        SectionHeader(
                            title: "已导入插件",
                            subtitle: sectionSubtitle
                        )

                        if isSelecting {
                            SourceSelectionControlRow(
                                allSelected: allSourcesSelected,
                                selectedCount: selectedIDs.count,
                                onToggleAll: { toggleSelectAll() }
                            )
                        }

                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(
                                Array(musicFreeSources.items.enumerated()),
                                id: \.element.id
                            ) { index, item in
                                MusicFreeSourceCard(
                                    item: item,
                                    priority: index + 1,
                                    isFirst: index == 0,
                                    isLast: index == musicFreeSources.items.count - 1,
                                    isSelecting: isSelecting,
                                    isSelected: selectedIDs.contains(item.id),
                                    onDelete: { pendingDeletion = item },
                                    onToggleSelection: { toggleSelection(item.id) }
                                )
                            }
                        }
                    }

                    Text("MusicFree 插件在本地 JavaScriptCore 中运行，可以向其代码指定的地址发起网络请求。订阅只是插件链接列表，应用会逐个下载并校验；单个插件失败不会影响其余插件。请只导入可信来源的订阅与插件。")
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.textTertiary)
                        .lineSpacing(4)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 8)
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .scrollIndicators(.hidden)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if isSelecting {
                    selectionBar
                }
            }
        }
        .navigationTitle("MusicFree 音源")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !musicFreeSources.items.isEmpty {
                    Button {
                        toggleSelectionMode()
                    } label: {
                        Text(
                            isSelecting
                                ? String(localized: "完成")
                                : String(localized: "选择")
                        )
                        .font(LXFont.body(14, weight: .medium))
                    }
                    .accessibilityLabel(
                        isSelecting
                            ? String(localized: "完成选择 MusicFree 音源")
                            : String(localized: "选择多个 MusicFree 音源")
                    )
                }

                Button {
                    Haptic.light()
                    showImport = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 17, weight: .semibold))
                }
                .accessibilityLabel("导入 MusicFree 音源")
                .disabled(isSelecting)
                .opacity(isSelecting ? 0.4 : 1)
            }
        }
        .sheet(isPresented: $showImport) {
            MusicFreeImportSheet()
        }
        .confirmationDialog(
            "删除 MusicFree 音源？",
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let item = pendingDeletion {
                    musicFreeSources.delete(item.id)
                    app.showToast(
                        String(localized: "已删除 MusicFree 音源「\(item.displayName)」"),
                        icon: "trash"
                    )
                }
                pendingDeletion = nil
            }
            Button("取消", role: .cancel) {
                pendingDeletion = nil
            }
        } message: {
            if let item = pendingDeletion {
                Text("将删除「\(item.displayName)」及其运行环境。来自同一订阅的其他插件不受影响。")
            }
        }
        .onChange(of: musicFreeSources.items.map(\.id)) { _, ids in
            selectedIDs.formIntersection(Set(ids))
            if ids.isEmpty {
                isSelecting = false
            }
        }
        .task {
            await musicFreeSources.start()
        }
    }

    // MARK: - Selection

    private var sectionSubtitle: String {
        if isSelecting {
            return String(localized: "点击卡片选择多个插件，已选择 \(selectedIDs.count) 个")
        }
        return String(localized: "列表顺序决定搜索与播放地址解析时的尝试优先级")
    }

    private var allSourcesSelected: Bool {
        !musicFreeSources.items.isEmpty
            && musicFreeSources.items.allSatisfy { selectedIDs.contains($0.id) }
    }

    private var selectionBar: some View {
        SourceBatchDeleteBar(
            selectedCount: selectedIDs.count,
            deleteTitle: String(localized: "删除 \(selectedIDs.count) 个 MusicFree 音源"),
            deleteAccessibilityLabel: String(
                localized: "删除所选的 \(selectedIDs.count) 个 MusicFree 音源"
            ),
            onCancel: { exitSelectionMode() },
            onDelete: { showBatchDeleteConfirm = true }
        )
        .confirmationDialog(
            String(localized: "删除选中的 \(selectedIDs.count) 个 MusicFree 音源？"),
            isPresented: $showBatchDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button(
                String(localized: "删除 \(selectedIDs.count) 个 MusicFree 音源"),
                role: .destructive
            ) {
                deleteSelectedSources()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除选中的 MusicFree 音源及其运行环境。来自同一订阅的其他插件不受影响。")
        }
    }

    private func toggleSelectionMode() {
        Haptic.light()
        if isSelecting {
            exitSelectionMode()
        } else {
            selectedIDs.removeAll()
            isSelecting = true
        }
    }

    private func exitSelectionMode() {
        isSelecting = false
        selectedIDs.removeAll()
    }

    private func toggleSelection(_ id: UUID) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    private func toggleSelectAll() {
        let all = Set(musicFreeSources.items.map(\.id))
        if selectedIDs == all {
            selectedIDs.removeAll()
        } else {
            selectedIDs = all
        }
    }

    private func deleteSelectedSources() {
        let ids = musicFreeSources.items.map(\.id).filter { selectedIDs.contains($0) }
        guard !ids.isEmpty else { return }
        let count = ids.count
        Haptic.light()
        musicFreeSources.delete(ids: ids)
        app.showToast(
            String(localized: "已删除 \(count) 个 MusicFree 音源"),
            icon: "trash"
        )
        exitSelectionMode()
    }

    // MARK: - Intro

    private var introCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                SourceIcon(symbol: MusicFreeBrand.symbol, tint: MusicFreeBrand.tint, size: 46)

                VStack(alignment: .leading, spacing: 4) {
                    Text("用 MusicFree 插件扩展曲库")
                        .font(LXFont.body(16, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                    Text("导入 MusicFree 订阅或单个插件。插件声明自己的平台、搜索类型和音质，歌曲搜索与播放地址都由插件在本地 JavaScriptCore 中完成。")
                        .font(LXFont.caption(12))
                        .foregroundStyle(LXPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .lineSpacing(3)
                }
            }

            if musicFreeSources.sourceCount > 0 {
                countTags
            }

            PrimaryButton(
                title: "导入 MusicFree 音源",
                icon: "plus.circle",
                expand: true
            ) {
                Haptic.light()
                showImport = true
            }
            .accessibilityLabel("导入 MusicFree 音源")

            HStack(alignment: .center, spacing: 10) {
                Text(
                    musicFreeSources.items.isEmpty
                        ? String(localized: "支持订阅链接、插件链接、粘贴和本地文件")
                        : String(localized: "初始化失败的插件可重试，远程插件可刷新配置")
                )
                    .font(LXFont.caption(11))
                    .foregroundStyle(LXPalette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 4)

                if !musicFreeSources.items.isEmpty {
                    Button {
                        recheckAll()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10, weight: .bold))
                            Text("重新检查")
                                .font(LXFont.caption(11, weight: .semibold))
                        }
                        .foregroundStyle(LXPalette.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(LXPalette.cardElevated.opacity(0.9)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 0.8))
                    }
                    .buttonStyle(PressableButtonStyle(scale: 0.96))
                    .accessibilityLabel("重新检查 MusicFree 音源状态")
                }
            }
        }
        .padding(16)
        .lxGlass(radius: 26)
    }

    private var countTags: some View {
        let total = musicFreeSources.sourceCount
        let ready = musicFreeSources.readySourceCount
        let failed = musicFreeSources.failedSourceCount
        return FlowLayout(spacing: 6, lineSpacing: 6) {
            CapsuleTag(
                text: String(localized: "\(total) 个插件"),
                icon: "shippingbox",
                tint: MusicFreeBrand.tint
            )
            CapsuleTag(
                text: String(localized: "\(ready) 个就绪"),
                icon: "checkmark.circle.fill",
                tint: ready > 0 ? LXPalette.success : LXPalette.textTertiary
            )
            CapsuleTag(
                text: String(localized: "\(failed) 个失败"),
                icon: "exclamationmark.triangle.fill",
                tint: failed > 0 ? LXPalette.danger : LXPalette.textTertiary
            )
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            String(
                localized: "MusicFree 插件共 \(total) 个，\(ready) 个就绪，\(failed) 个失败"
            )
        )
    }

    private func recheckAll() {
        guard !musicFreeSources.items.isEmpty else { return }
        Haptic.light()
        var retried = 0
        for item in musicFreeSources.items where item.record.enabled {
            switch item.state {
            case .failed, .idle:
                musicFreeSources.retry(item.id)
                retried += 1
            case .initializing, .ready:
                break
            }
        }
        if retried > 0 {
            app.showToast(
                String(localized: "正在重新初始化 \(retried) 个插件"),
                icon: "arrow.clockwise"
            )
            Task { await musicFreeSources.start() }
        } else {
            app.showToast(
                String(localized: "没有需要重新初始化的插件"),
                icon: "checkmark.circle"
            )
        }
    }
}

// MARK: - Plugin card

private struct MusicFreeSourceCard: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var musicFreeSources: MusicFreeSourceManager
    @EnvironmentObject private var sourceHealth: SourceHealthCenter

    let item: MusicFreeSourceItem
    let priority: Int
    let isFirst: Bool
    let isLast: Bool
    let isSelecting: Bool
    let isSelected: Bool
    let onDelete: () -> Void
    let onToggleSelection: () -> Void

    @State private var isRefreshing = false
    @State private var isExpanded = false
    @State private var showUserVariables = false

    private var isEnabled: Bool {
        musicFreeSources.items.first(where: { $0.id == item.id })?.record.enabled
            ?? item.record.enabled
    }

    private var isBusy: Bool {
        isRefreshing || item.state == .initializing
    }

    private var remoteURL: URL? {
        guard let raw = item.record.sourceURL?.lxTrimmed, !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }

    private var failureMessage: String? {
        item.lastErrorDescription
    }

    private var isFromSubscription: Bool {
        if item.record.subscriptionURL != nil { return true }
        return !(item.record.subscriptionName?.lxTrimmed.isEmpty ?? true)
    }

    private var status: (label: String, icon: String, tint: Color) {
        if isRefreshing {
            return (String(localized: "正在刷新配置…"), "arrow.down.circle", LXPalette.warning)
        }
        if case .failed = item.state {
            return (
                String(localized: "初始化失败"),
                "exclamationmark.triangle.fill",
                LXPalette.danger
            )
        }
        if item.state == .initializing {
            return (
                String(localized: "初始化中…"),
                "arrow.triangle.2.circlepath",
                LXPalette.warning
            )
        }
        if !isEnabled {
            return (
                String(localized: "已停用"),
                "pause.circle.fill",
                LXPalette.textTertiary
            )
        }
        if item.state == .idle {
            return (
                String(localized: "等待初始化"),
                "clock",
                LXPalette.textSecondary
            )
        }
        return (
            String(localized: "就绪"),
            "checkmark.circle.fill",
            LXPalette.success
        )
    }

    private var retryMenuTitle: String {
        switch item.state {
        case .failed:
            return String(localized: "重试初始化")
        case .idle:
            return String(localized: "初始化")
        case .initializing:
            return String(localized: "正在初始化…")
        case .ready:
            return String(localized: "重新初始化")
        }
    }

    private var refreshMenuTitle: String {
        isRefreshing
            ? String(localized: "正在刷新远程配置…")
            : String(localized: "刷新远程配置")
    }

    private var userVariablesMenuTitle: String {
        let hasCookie = item.userVariableDescriptors.contains { descriptor in
            [descriptor.key, descriptor.name, descriptor.hint ?? ""]
                .joined(separator: " ")
                .lowercased()
                .contains("cookie")
        }
        let base = hasCookie
            ? String(localized: "设置 Cookie 等")
            : String(localized: "用户变量")
        let filled = item.filledUserVariableCount
        return filled > 0 ? "\(base) (\(filled))" : base
    }

    private var metadataSummary: String {
        musicFreeMetadataSummary(
            platform: item.record.metadata.platform,
            version: item.record.metadata.version,
            author: item.record.metadata.author
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                if isSelecting {
                    SourceSelectionIndicator(
                        isSelected: isSelected,
                        tint: settings.settings.accent.primary
                    )
                    .padding(.top, 2)
                }

                SourceIcon(symbol: MusicFreeBrand.symbol, tint: MusicFreeBrand.tint, size: 42)
                    .opacity(isEnabled ? 1 : 0.5)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(item.displayName)
                            .font(LXFont.body(15, weight: .semibold))
                            .foregroundStyle(LXPalette.textPrimary)
                            .lineLimit(1)

                        Text("P\(priority)")
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .foregroundStyle(LXPalette.textTertiary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(LXPalette.textTertiary.opacity(0.12)))
                            .accessibilityLabel("优先级 \(priority)")
                    }

                    Text(metadataSummary)
                        .font(LXFont.caption(11, weight: .semibold))
                        .foregroundStyle(LXPalette.textSecondary)
                        .lineLimit(1)

                    FlowLayout(spacing: 6, lineSpacing: 6) {
                        CapsuleTag(
                            text: status.label,
                            icon: status.icon,
                            tint: status.tint,
                            filled: true
                        )
                        if isFromSubscription {
                            CapsuleTag(
                                text: "来自订阅",
                                icon: "shippingbox",
                                tint: LXPalette.textTertiary
                            )
                        }
                        if let healthResult = sourceHealth.result(forMusicFreeSourceID: item.id) {
                            SourceHealthBadge(result: healthResult)
                        }
                        if isBusy {
                            ProgressView()
                                .tint(LXPalette.textSecondary)
                                .scaleEffect(0.65)
                        }
                    }
                }

                Spacer(minLength: 4)

                if !isSelecting {
                    trailingControls
                }
            }

            if isExpanded, !isSelecting, !item.record.metadata.description.isEmpty {
                Text(item.record.metadata.description)
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(2)
            }

            if isExpanded, !isSelecting {
                capabilities
            }

            if isExpanded, !isSelecting,
               let sourceURL = item.record.sourceURL, !sourceURL.isEmpty {
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "link")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.top, 1)
                    Text("来源：\(sourceURL)")
                        .font(LXFont.caption(10))
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(LXPalette.textTertiary)
            }

            if !isSelecting,
               let playbackError = item.lastPlaybackError,
               item.state == .ready,
               isEnabled {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.top, 1)
                    Text("最近解析播放地址失败：\(playbackError)")
                        .font(LXFont.caption(11))
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(LXPalette.warning)
            }

            if let failureMessage {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.top, 1)
                    Text(AppLocalization.string(failureMessage))
                        .font(LXFont.caption(11))
                        .lineLimit(5)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(LXPalette.danger)

                if isEnabled, !isSelecting {
                    Button {
                        Haptic.light()
                        musicFreeSources.retry(item.id)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10, weight: .bold))
                            Text("重试初始化")
                                .font(LXFont.caption(11, weight: .semibold))
                        }
                        .foregroundStyle(LXPalette.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(LXPalette.cardElevated.opacity(0.9)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 0.8))
                    }
                    .buttonStyle(PressableButtonStyle(scale: 0.96))
                    .disabled(isBusy)
                    .accessibilityLabel("重试初始化 MusicFree 音源 \(item.displayName)")
                }
            }
        }
        .padding(12)
        .lxCard(radius: 22, color: LXPalette.card.opacity(0.94), shadow: false)
        .overlay {
            if isSelecting, isSelected {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(settings.settings.accent.primary, lineWidth: 2)
            }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(
            TapGesture().onEnded {
                if isSelecting {
                    onToggleSelection()
                }
            }
        )
        .opacity(isEnabled ? 1 : 0.72)
        .sheet(isPresented: $showUserVariables) {
            MusicFreeUserVariablesSheet(sourceID: item.id)
        }
    }

    private var trailingControls: some View {
        VStack(spacing: 8) {
            Toggle(
                "",
                isOn: Binding(
                    get: { isEnabled },
                    set: { newValue in
                        let current = musicFreeSources.items
                            .first(where: { $0.id == item.id })?
                            .record.enabled ?? item.record.enabled
                        guard newValue != current else { return }
                        Haptic.selection()
                        musicFreeSources.setEnabled(newValue, for: item.id)
                    }
                )
            )
            .labelsHidden()
            .tint(settings.settings.accent.primary)
            .scaleEffect(0.85)
            .accessibilityLabel(
                isEnabled
                    ? String(localized: "停用 MusicFree 音源 \(item.displayName)")
                    : String(localized: "启用 MusicFree 音源 \(item.displayName)")
            )

            Button {
                Haptic.selection()
                isExpanded.toggle()
            } label: {
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(LXPalette.textTertiary)
                    .frame(width: 30, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                isExpanded
                    ? String(localized: "收起 MusicFree 音源 \(item.displayName) 详情")
                    : String(localized: "展开 MusicFree 音源 \(item.displayName) 详情")
            )

            Menu {
                Button {
                    musicFreeSources.pin(item.id)
                } label: {
                    Label("置顶优先级", systemImage: "arrow.up.to.line")
                }
                .disabled(isFirst)

                Button {
                    musicFreeSources.move(item.id, by: -1)
                } label: {
                    Label("提高优先级", systemImage: "arrow.up")
                }
                .disabled(isFirst)

                Button {
                    musicFreeSources.move(item.id, by: 1)
                } label: {
                    Label("降低优先级", systemImage: "arrow.down")
                }
                .disabled(isLast)

                Divider()

                // The manager only restarts idle or failed plugins; a
                // ready plugin has no force-reload API, so keep this
                // action unavailable instead of presenting a no-op.
                Button {
                    Haptic.light()
                    musicFreeSources.retry(item.id)
                } label: {
                    Label(retryMenuTitle, systemImage: "arrow.clockwise")
                }
                .disabled(isBusy || !isEnabled || item.state == .ready)

                Button {
                    refreshRemote()
                } label: {
                    Label(refreshMenuTitle, systemImage: "arrow.down.circle")
                }
                .disabled(isBusy || remoteURL == nil)

                Button {
                    Haptic.light()
                    showUserVariables = true
                } label: {
                    Label(userVariablesMenuTitle, systemImage: "key.horizontal")
                }
                .disabled(isRefreshing)

                Divider()

                Button(role: .destructive, action: onDelete) {
                    Label("删除 MusicFree 音源", systemImage: "trash")
                }
                .disabled(isRefreshing)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(LXPalette.textTertiary)
                    .frame(width: 30, height: 24)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("\(item.displayName) 更多操作")
        }
    }

    private var capabilities: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("支持音质")
                .font(LXFont.caption(10, weight: .semibold))
                .foregroundStyle(LXPalette.textTertiary)

            if item.qualitys.isEmpty {
                Text("未声明音质，按插件默认提供")
                    .font(LXFont.caption(11))
                    .foregroundStyle(LXPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(Array(item.qualitys.enumerated()), id: \.offset) { _, quality in
                        CapsuleTag(text: quality, icon: "waveform", tint: LXPalette.textSecondary)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                    String(localized: "支持音质：\(item.qualitys.joined(separator: "、"))")
                )
            }

            Text("搜索类型")
                .font(LXFont.caption(10, weight: .semibold))
                .foregroundStyle(LXPalette.textTertiary)

            if item.searchTypes.isEmpty {
                Text(
                    item.supportsMusicSearch
                        ? String(localized: "未声明搜索类型限制，可使用音乐搜索")
                        : String(localized: "未声明搜索类型限制，但插件未提供 search 方法")
                )
                    .font(LXFont.caption(11))
                    .foregroundStyle(
                        item.supportsMusicSearch ? LXPalette.textSecondary : LXPalette.warning
                    )
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(Array(item.searchTypes.enumerated()), id: \.offset) { _, type in
                        CapsuleTag(
                            text: searchTypeLabel(type),
                            icon: "magnifyingglass",
                            tint: LXPalette.textSecondary
                        )
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                    String(localized: "搜索类型：\(item.searchTypes.map(searchTypeLabel).joined(separator: "、"))")
                )

                if !item.supportsMusicSearch {
                    Text("声明的搜索类型不包含音乐")
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func searchTypeLabel(_ raw: String) -> String {
        switch raw.lowercased() {
        case "music":
            return String(localized: "音乐")
        case "album":
            return String(localized: "专辑")
        case "artist":
            return String(localized: "歌手")
        case "sheet", "playlist":
            return String(localized: "歌单")
        case "voice":
            return String(localized: "有声")
        default:
            return raw
        }
    }

    private func refreshRemote() {
        guard !isRefreshing else { return }
        guard remoteURL != nil else {
            app.showToast(
                String(localized: "该插件没有可用的远程地址"),
                icon: "link.badge.plus"
            )
            return
        }
        Haptic.light()
        isRefreshing = true
        Task { @MainActor in
            defer { isRefreshing = false }
            do {
                let record = try await musicFreeSources.refreshFromRemote(for: item.id)
                Haptic.success()
                app.showToast(
                    String(
                        localized: "已刷新 MusicFree 音源「\(record.displayName)」v\(record.metadata.version)"
                    ),
                    icon: "arrow.down.circle"
                )
            } catch is CancellationError {
                // The plugin was deleted while its update ran.
            } catch {
                Haptic.warning()
                app.showToast(
                    String(localized: "刷新 MusicFree 音源失败：\(error.localizedDescription)"),
                    icon: "exclamationmark.triangle"
                )
            }
        }
    }
}

// MARK: - User variables sheet

/// Editor for the Cookie/Token-like variables a MusicFree plugin declares
/// through `module.exports.userVariables`.
private struct MusicFreeUserVariablesSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var musicFreeSources: MusicFreeSourceManager
    @EnvironmentObject private var sourceHealth: SourceHealthCenter

    let sourceID: UUID

    @State private var values: [String: String] = [:]
    @State private var revealedKeys: Set<String> = []
    @State private var loaded = false
    @State private var isSaving = false
    @State private var errorMessage: String?

    private var item: MusicFreeSourceItem? {
        musicFreeSources.item(withID: sourceID)
    }

    private var descriptors: [MusicFreeUserVariable] {
        item?.userVariableDescriptors ?? []
    }

    private var filledCount: Int {
        descriptors.filter { descriptor in
            isFilled(descriptor.key)
        }.count
    }

    private var isEnabled: Bool {
        item?.record.enabled ?? false
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        headerCard

                        if descriptors.isEmpty {
                            emptyCard
                        } else {
                            variableList
                            clearButton
                        }

                        hintCard

                        if let errorMessage {
                            errorCard(errorMessage)
                        }

                        PrimaryButton(
                            title: isSaving
                                ? String(localized: "正在保存并重新加载…")
                                : String(localized: "保存并生效"),
                            icon: "checkmark.circle",
                            expand: true
                        ) {
                            save()
                        }
                        .disabled(isSaving || descriptors.isEmpty)
                        .opacity(descriptors.isEmpty ? 0.45 : 1)
                        .accessibilityLabel("保存用户变量并重新加载插件")
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 26)
                }
                .scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle("用户变量")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") {
                        dismiss()
                    }
                    .font(LXFont.body(14, weight: .medium))
                    .disabled(isSaving)
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(isSaving)
        .onAppear {
            loadIfNeeded()
        }
    }

    private var headerCard: some View {
        HStack(alignment: .top, spacing: 12) {
            SourceIcon(symbol: "key.horizontal.fill", tint: MusicFreeBrand.tint, size: 44)

            VStack(alignment: .leading, spacing: 5) {
                Text(item?.displayName ?? String(localized: "MusicFree 音源"))
                    .font(LXFont.body(16, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)
                    .lineLimit(2)

                Text("这些是插件声明的用户变量，会通过 env.getUserVariables() 提供。")
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(2)

                HStack(spacing: 6) {
                    CapsuleTag(
                        text: String(localized: "已设置 \(filledCount)/\(descriptors.count)"),
                        icon: "checkmark.circle",
                        tint: filledCount > 0 ? LXPalette.success : LXPalette.textTertiary
                    )
                    if !isEnabled {
                        CapsuleTag(
                            text: "已停用",
                            icon: "pause.circle.fill",
                            tint: LXPalette.textTertiary
                        )
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                    String(
                        localized: "已设置 \(filledCount) 个用户变量，共 \(descriptors.count) 个"
                    )
                )
            }
        }
        .padding(16)
        .lxGlass(radius: 24)
    }

    private var emptyCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "key.slash")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(LXPalette.textTertiary)
            Text("此插件未声明用户变量")
                .font(LXFont.body(14, weight: .semibold))
                .foregroundStyle(LXPalette.textPrimary)
            Text("当前插件没有通过 userVariables 声明 Cookie、Token 等可填写项。刷新或替换为声明了用户变量的插件版本后，可在这里填写。")
                .font(LXFont.caption(12))
                .foregroundStyle(LXPalette.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(2)
        }
        .frame(maxWidth: .infinity)
        .padding(20)
        .lxCard(radius: 24, color: LXPalette.card.opacity(0.94), shadow: false)
    }

    private var variableList: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(descriptors) { variable in
                variableField(variable)
            }
        }
    }

    private func variableField(_ variable: MusicFreeUserVariable) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(variable.displayName)
                    .font(LXFont.body(14, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(variable.key)
                    .font(LXFont.mono(10))
                    .foregroundStyle(LXPalette.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 4)

                if isFilled(variable.key) {
                    CapsuleTag(
                        text: "已设置",
                        icon: "checkmark.circle.fill",
                        tint: LXPalette.success,
                        filled: true
                    )
                }
            }

            if let hint = variable.hint?.lxTrimmed, !hint.isEmpty {
                Text(AppLocalization.string(hint))
                    .font(LXFont.caption(11))
                    .foregroundStyle(LXPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(2)
            }

            inputField(for: variable)
        }
        .padding(12)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(LXPalette.card.opacity(0.62))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(LXPalette.stroke, lineWidth: 0.8)
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func inputField(for variable: MusicFreeUserVariable) -> some View {
        let fieldPlaceholder = placeholder(for: variable)
        let text = binding(for: variable)

        if variable.prefersMultilineInput {
            TextField(fieldPlaceholder, text: text, axis: .vertical)
                .font(LXFont.mono(12))
                .foregroundStyle(LXPalette.textPrimary)
                .lineLimit(2...6)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(inputBackground)
                .overlay(inputBorder)
                .accessibilityLabel("\(variable.displayName)（\(variable.key)）")
        } else if variable.usesSecureField {
            HStack(spacing: 8) {
                Group {
                    if revealedKeys.contains(variable.key) {
                        TextField(fieldPlaceholder, text: text)
                    } else {
                        SecureField(fieldPlaceholder, text: text)
                    }
                }
                .font(LXFont.mono(12))
                .foregroundStyle(LXPalette.textPrimary)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                Button {
                    Haptic.selection()
                    if revealedKeys.contains(variable.key) {
                        revealedKeys.remove(variable.key)
                    } else {
                        revealedKeys.insert(variable.key)
                    }
                } label: {
                    Image(
                        systemName: revealedKeys.contains(variable.key) ? "eye.slash" : "eye"
                    )
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(LXPalette.textSecondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    revealedKeys.contains(variable.key)
                        ? String(localized: "隐藏 \(variable.displayName)")
                        : String(localized: "显示 \(variable.displayName)")
                )
            }
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .frame(minHeight: 40)
            .background(inputBackground)
            .overlay(inputBorder)
            .accessibilityElement(children: .contain)
        } else {
            TextField(fieldPlaceholder, text: text)
                .font(LXFont.mono(12))
                .foregroundStyle(LXPalette.textPrimary)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(inputBackground)
                .overlay(inputBorder)
                .accessibilityLabel("\(variable.displayName)（\(variable.key)）")
        }
    }

    private var inputBackground: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(LXPalette.card.opacity(0.56))
    }

    private var inputBorder: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(LXPalette.stroke, lineWidth: 0.8)
    }

    private var clearButton: some View {
        Button {
            Haptic.light()
            for descriptor in descriptors {
                values[descriptor.key] = ""
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "xmark.circle")
                    .font(.system(size: 11, weight: .semibold))
                Text("清空全部")
                    .font(LXFont.caption(12, weight: .semibold))
            }
            .foregroundStyle(LXPalette.danger)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Capsule().fill(LXPalette.card.opacity(0.72)))
            .overlay(Capsule().strokeBorder(LXPalette.stroke, lineWidth: 0.8))
        }
        .buttonStyle(PressableButtonStyle(scale: 0.96))
        .disabled(filledCount == 0 || isSaving)
        .opacity(filledCount == 0 ? 0.45 : 1)
        .accessibilityLabel("清空全部用户变量")
    }

    private var hintCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "info.circle")
                    .font(.system(size: 10, weight: .semibold))
                Text("提示")
                    .font(LXFont.caption(10, weight: .semibold))
            }
            .foregroundStyle(LXPalette.textTertiary)

            Text("Cookie、Token 等值只保存在本机，并会在插件重新加载后通过 env.getUserVariables() 提供。部分 MusicFree 插件需要 Cookie 才能搜索或解析播放地址。修改后点击保存会重新加载插件；清空字段可移除对应变量。")
                .font(LXFont.caption(11))
                .foregroundStyle(LXPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(3)

            if !isEnabled {
                Text("音源当前已停用；保存只会更新变量，不会自动启用音源。")
                    .font(LXFont.caption(11))
                    .foregroundStyle(LXPalette.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(2)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lxCard(radius: 20, color: LXPalette.card.opacity(0.78), shadow: false)
    }

    private func errorCard(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .padding(.top, 1)
            Text(AppLocalization.string(message))
                .font(LXFont.caption(11))
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(LXPalette.danger)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(LXPalette.danger.opacity(0.1))
        }
        .accessibilityElement(children: .combine)
    }

    private func isFilled(_ key: String) -> Bool {
        let value = values[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !value.isEmpty
    }

    private func binding(for variable: MusicFreeUserVariable) -> Binding<String> {
        Binding(
            get: { values[variable.key] ?? "" },
            set: { newValue in values[variable.key] = newValue }
        )
    }

    private func placeholder(for variable: MusicFreeUserVariable) -> String {
        if let defaultValue = variable.defaultValue, !defaultValue.isEmpty {
            return defaultValue
        }
        if variable.prefersMultilineInput {
            return String(localized: "粘贴 Cookie 或长文本")
        }
        return String(localized: "请输入 \(variable.key)")
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        values = item?.record.userVariables ?? [:]
    }

    private func save() {
        guard !isSaving else { return }
        isSaving = true
        errorMessage = nil
        Haptic.light()
        let valuesToSave = values
        let wasEnabled = isEnabled
        Task { @MainActor in
            defer { isSaving = false }
            do {
                let reinitialized = try await musicFreeSources.setUserVariables(
                    for: sourceID,
                    values: valuesToSave
                )
                if reinitialized, wasEnabled {
                    sourceHealth.startCheckSource(
                        kind: .musicFree,
                        sourceID: sourceID.uuidString
                    )
                    Haptic.success()
                    app.showToast(
                        String(localized: "已保存用户变量并重新加载插件"),
                        icon: "key.horizontal"
                    )
                } else {
                    Haptic.success()
                    app.showToast(
                        String(localized: "已保存用户变量，启用后生效"),
                        icon: "key.horizontal"
                    )
                }
                dismiss()
            } catch {
                Haptic.warning()
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Import sheet

private struct MusicFreeImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var musicFreeSources: MusicFreeSourceManager
    @EnvironmentObject private var sourceHealth: SourceHealthCenter

    @State private var mode: ImportMode = .subscription
    @State private var subscriptionURL = ""
    @State private var pluginURL = ""
    @State private var pastedText = ""
    @State private var isLoading = false
    @State private var progressText = ""
    @State private var errorMessage: String?
    @State private var subscriptionResult: MusicFreeSubscriptionImportResult?
    @State private var importedPlugin: MusicFreeSourceRecord?
    @State private var showFileImporter = false

    enum ImportMode: String, CaseIterable, Identifiable {
        case subscription
        case plugin
        case paste
        case file

        var id: String { rawValue }

        var title: String {
            switch self {
            case .subscription: return String(localized: "订阅链接")
            case .plugin: return String(localized: "插件链接")
            case .paste: return String(localized: "粘贴内容")
            case .file: return String(localized: "本地文件")
            }
        }
    }

    private var hasOutcome: Bool {
        subscriptionResult != nil || importedPlugin != nil
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        intro

                        if hasOutcome {
                            outcomeContent
                        } else {
                            PillSegmentedControl(
                                options: ImportMode.allCases,
                                selection: $mode,
                                title: { $0.title }
                            )
                            .disabled(isLoading)

                            modeContent
                            footerNote
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 26)
                }
                .scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle("导入 MusicFree 音源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(
                        hasOutcome
                            ? String(localized: "关闭")
                            : String(localized: "取消")
                    ) {
                        dismiss()
                    }
                    .font(LXFont.body(14, weight: .medium))
                    .disabled(isLoading)
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.data],
                allowsMultipleSelection: false
            ) { result in
                handleFileSelection(result)
            }
            .alert(
                "导入失败",
                isPresented: Binding(
                    get: { errorMessage != nil },
                    set: { if !$0 { errorMessage = nil } }
                )
            ) {
                Button("好", role: .cancel) {
                    errorMessage = nil
                }
            } message: {
                Text(errorMessage ?? "")
            }
            .onChange(of: mode) { _, _ in
                errorMessage = nil
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(isLoading)
    }

    private var intro: some View {
        HStack(alignment: .top, spacing: 12) {
            SourceIcon(symbol: MusicFreeBrand.symbol, tint: MusicFreeBrand.tint, size: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text("导入 MusicFree 订阅或插件")
                    .font(LXFont.body(16, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)
                Text("MusicFree 订阅（形如 {desc, plugins: [...]} 的 JSON）会一次安装其中列出的插件；单个插件也可以从链接、粘贴脚本或本地文件导入。")
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(3)
            }
        }
        .padding(16)
        .lxGlass(radius: 24)
    }

    private var footerNote: some View {
        Text("插件在本地 JavaScriptCore 中运行，可以向其代码指定的地址发起网络请求。使用相同 platform 的插件会被替换，原有启用状态与导入时间保留。请只导入可信来源的订阅与插件。")
            .font(LXFont.caption(11))
            .foregroundStyle(LXPalette.textTertiary)
            .lineSpacing(3)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, 8)
    }

    @ViewBuilder
    private var outcomeContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            SourceHealthImportProgress()
            if let result = subscriptionResult {
                subscriptionResultSection(result)
            } else if let record = importedPlugin {
                pluginSuccessSection(record)
            }
        }
    }

    @ViewBuilder
    private var modeContent: some View {
        switch mode {
        case .subscription:
            subscriptionContent
        case .plugin:
            pluginContent
        case .paste:
            pasteContent
        case .file:
            fileContent
        }
    }

    // MARK: Subscription link

    private var subscriptionContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("粘贴 MusicFree 订阅链接（JSON 中包含 plugins 数组）。应用会下载订阅并逐个导入其中的插件，单个插件失败不会影响其他插件。")
                .font(LXFont.caption(12))
                .foregroundStyle(LXPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(3)

            urlField(
                placeholder: "https://example.com/subscription.json",
                text: $subscriptionURL,
                accessibilityLabel: String(localized: "MusicFree 订阅链接"),
                onSubmit: importSubscriptionFromURL
            )

            if isLoading {
                loadingBanner(progressText)
            } else {
                PrimaryButton(title: "导入订阅", icon: "arrow.down.circle", expand: true) {
                    importSubscriptionFromURL()
                }
                .disabled(subscriptionURL.lxTrimmed.isEmpty)
                .opacity(subscriptionURL.lxTrimmed.isEmpty ? 0.45 : 1)
                .accessibilityLabel("导入 MusicFree 订阅")
            }

            Text("订阅中的相对插件链接会按订阅地址解析。也可以使用「本地文件」导入已下载的订阅 JSON。")
                .font(LXFont.caption(11))
                .foregroundStyle(LXPalette.textTertiary)
                .lineSpacing(2)
        }
        .padding(16)
        .lxGlass(radius: 24)
    }

    // MARK: Plugin link

    private var pluginContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("粘贴单个 MusicFree 插件脚本的 http/https 地址。应用会下载、校验并初始化插件，成功后立即启用；同平台的旧插件会被替换。")
                .font(LXFont.caption(12))
                .foregroundStyle(LXPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(3)

            urlField(
                placeholder: "https://example.com/musicfree-plugin.js",
                text: $pluginURL,
                accessibilityLabel: String(localized: "MusicFree 插件链接"),
                onSubmit: importPluginFromURL
            )

            if isLoading {
                loadingBanner(progressText)
            } else {
                PrimaryButton(title: "导入插件", icon: "arrow.down.circle", expand: true) {
                    importPluginFromURL()
                }
                .disabled(pluginURL.lxTrimmed.isEmpty)
                .opacity(pluginURL.lxTrimmed.isEmpty ? 0.45 : 1)
                .accessibilityLabel("导入 MusicFree 插件")
            }

            Text("也可以使用「粘贴内容」或「本地文件」导入插件脚本。")
                .font(LXFont.caption(11))
                .foregroundStyle(LXPalette.textTertiary)
                .lineSpacing(2)
        }
        .padding(16)
        .lxGlass(radius: 24)
    }

    // MARK: Paste

    private var pasteContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                smallAction("粘贴剪贴板", icon: "doc.on.clipboard") {
                    pastePastedText()
                }

                if !pastedText.lxTrimmed.isEmpty {
                    smallAction("清空", icon: "xmark") {
                        pastedText = ""
                        errorMessage = nil
                    }
                }

                Spacer(minLength: 0)
            }

            ZStack(alignment: .topLeading) {
                if pastedText.lxTrimmed.isEmpty {
                    Text("在这里粘贴 MusicFree 订阅 JSON 或插件脚本…")
                        .font(LXFont.mono(12.5))
                        .foregroundStyle(LXPalette.textTertiary)
                        .padding(.top, 15)
                        .padding(.leading, 14)
                        .allowsHitTesting(false)
                }

                TextEditor(text: $pastedText)
                    .font(LXFont.mono(12.5))
                    .foregroundStyle(LXPalette.textPrimary)
                    .scrollContentBackground(.hidden)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .padding(8)
                    .frame(height: 320)
                    .disabled(isLoading)
            }
            .background {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(LXPalette.card.opacity(0.56))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(LXPalette.stroke, lineWidth: 0.8)
            }

            if isLoading {
                loadingBanner(progressText)
            } else {
                PrimaryButton(title: "识别并导入", icon: "square.and.arrow.down", expand: true) {
                    importPastedText()
                }
                .disabled(pastedText.lxTrimmed.isEmpty)
                .opacity(pastedText.lxTrimmed.isEmpty ? 0.45 : 1)
                .accessibilityLabel("识别并导入 MusicFree 订阅或插件")
            }

            Text("应用会自动识别订阅 JSON（根数组或 plugins 数组）或包含 getMediaSource 的 MusicFree 插件脚本。")
                .font(LXFont.caption(11))
                .foregroundStyle(LXPalette.textTertiary)
                .lineSpacing(2)
        }
        .padding(16)
        .lxGlass(radius: 24)
    }

    // MARK: File

    private var fileContent: some View {
        VStack(spacing: 12) {
            Button {
                Haptic.light()
                showFileImporter = true
            } label: {
                VStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(settings.settings.accent.gradient)
                            .opacity(0.16)
                            .frame(width: 64, height: 64)
                        Image(systemName: "doc.badge.plus")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(settings.settings.accent.primary)
                    }

                    Text("选择订阅或插件文件")
                        .font(LXFont.body(15, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)

                    Text("支持 MusicFree 订阅 .json 和单个插件 .js（或其他纯文本）。应用会根据内容自动识别，确认后直接导入。")
                        .font(LXFont.caption(12))
                        .foregroundStyle(LXPalette.textSecondary)
                        .multilineTextAlignment(.center)
                        .lineSpacing(3)
                        .padding(.horizontal, 14)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 34)
                .lxGlass(radius: 24)
            }
            .buttonStyle(PressableButtonStyle(scale: 0.99))
            .disabled(isLoading)
            .accessibilityLabel("选择 MusicFree 订阅或插件文件")

            if isLoading {
                loadingBanner(progressText)
            }

            Text("也可以把订阅 JSON 或插件脚本复制到剪贴板，使用「粘贴内容」导入。")
                .font(LXFont.caption(11))
                .foregroundStyle(LXPalette.textTertiary)
                .multilineTextAlignment(.center)
                .lineSpacing(2)
        }
    }

    // MARK: Shared controls

    private func urlField(
        placeholder: String,
        text: Binding<String>,
        accessibilityLabel: String,
        onSubmit: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "link")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(LXPalette.textTertiary)

            TextField(placeholder, text: text)
                .font(LXFont.body(14))
                .foregroundStyle(LXPalette.textPrimary)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit(onSubmit)
                .disabled(isLoading)
                .accessibilityLabel(accessibilityLabel)

            Button {
                pasteClipboardURL(into: text)
            } label: {
                Image(systemName: "doc.on.clipboard")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(LXPalette.textSecondary)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(LXPalette.card.opacity(0.72)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("粘贴链接")
            .disabled(isLoading)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 52)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(LXPalette.card.opacity(0.56))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(LXPalette.stroke, lineWidth: 0.8)
        }
    }

    private func smallAction(
        _ title: String,
        icon: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                Text(AppLocalization.string(title))
                    .font(LXFont.caption(11, weight: .semibold))
            }
            .foregroundStyle(LXPalette.textPrimary)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Capsule().fill(LXPalette.card.opacity(0.72)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 0.8))
        }
        .buttonStyle(PressableButtonStyle(scale: 0.96))
        .disabled(isLoading)
    }

    private func loadingBanner(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                .tint(.white)
            Text(AppLocalization.string(text))
                .font(LXFont.body(15, weight: .semibold))
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
        .frame(minHeight: 50)
        .background(Capsule().fill(settings.settings.accent.gradient))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))
    }

    // MARK: Outcome sections

    private func subscriptionResultSection(
        _ result: MusicFreeSubscriptionImportResult
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 8) {
                Image(
                    systemName: result.failedCount == 0
                        ? "checkmark.circle.fill"
                        : "exclamationmark.triangle.fill"
                )
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(
                        result.failedCount == 0 ? LXPalette.success : LXPalette.warning
                    )
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    Text("订阅导入结果")
                        .font(LXFont.body(15, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                    if let title = result.title, !title.isEmpty {
                        Text(title)
                            .font(LXFont.caption(11))
                            .foregroundStyle(LXPalette.textSecondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 4)

                CapsuleTag(
                    text: String(localized: "\(result.succeededCount)/\(result.totalCount) 成功"),
                    icon: "checklist",
                    tint: result.failedCount == 0 ? LXPalette.success : LXPalette.warning,
                    filled: true
                )
            }

            if let sourceURL = result.sourceURL, !sourceURL.isEmpty {
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "link")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.top, 1)
                    Text(sourceURL)
                        .font(LXFont.caption(10))
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(LXPalette.textTertiary)
            }

            Text(resultSummary(result))
                .font(LXFont.caption(11, weight: .semibold))
                .foregroundStyle(
                    result.failedCount == 0 ? LXPalette.success : LXPalette.warning
                )
                .fixedSize(horizontal: false, vertical: true)

            if result.totalCount == 0 {
                Text("订阅中没有插件。")
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(result.entries) { entry in
                        importResultRow(entry)
                    }
                }
            }

            PrimaryButton(title: "完成", icon: "checkmark", expand: true) {
                finish()
            }
            .accessibilityLabel("完成 MusicFree 订阅导入")

            HStack {
                Spacer(minLength: 0)
                smallAction("继续导入", icon: "plus") {
                    resetOutcome()
                }
                .accessibilityLabel("继续导入 MusicFree 音源")
                Spacer(minLength: 0)
            }
        }
        .padding(16)
        .lxCard(radius: 24, color: LXPalette.card.opacity(0.94), shadow: false)
    }

    private func pluginSuccessSection(_ record: MusicFreeSourceRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(LXPalette.success)
                Text("插件已导入")
                    .font(LXFont.body(15, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)
                Spacer(minLength: 4)
                CapsuleTag(
                    text: record.enabled
                        ? String(localized: "已启用")
                        : String(localized: "保持停用"),
                    icon: record.enabled ? "checkmark.circle.fill" : "pause.circle.fill",
                    tint: record.enabled ? LXPalette.success : LXPalette.textTertiary,
                    filled: record.enabled
                )
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(record.displayName)
                    .font(LXFont.title(18))
                    .foregroundStyle(LXPalette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(
                    musicFreeMetadataSummary(
                        platform: record.metadata.platform,
                        version: record.metadata.version,
                        author: record.metadata.author
                    )
                )
                    .font(LXFont.caption(11, weight: .semibold))
                    .foregroundStyle(LXPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !record.metadata.description.isEmpty {
                Text(record.metadata.description)
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            FlowLayout(spacing: 6, lineSpacing: 6) {
                if record.qualitys.isEmpty {
                    CapsuleTag(
                        text: "未声明音质",
                        icon: "waveform",
                        tint: LXPalette.textTertiary
                    )
                } else {
                    ForEach(Array(record.qualitys.enumerated()), id: \.offset) { _, quality in
                        CapsuleTag(text: quality, icon: "waveform", tint: LXPalette.textSecondary)
                    }
                }

                if record.supportedSearchTypes.isEmpty {
                    CapsuleTag(
                        text: "搜索类型未限制",
                        icon: "magnifyingglass",
                        tint: LXPalette.textTertiary
                    )
                } else {
                    ForEach(
                        Array(record.supportedSearchTypes.enumerated()),
                        id: \.offset
                    ) { _, type in
                        CapsuleTag(
                            text: type,
                            icon: "magnifyingglass",
                            tint: LXPalette.textSecondary
                        )
                    }
                }
            }

            if let sourceURL = record.sourceURL, !sourceURL.isEmpty {
                Text("来源：\(sourceURL)")
                    .font(LXFont.caption(10))
                    .foregroundStyle(LXPalette.textTertiary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
            }

            PrimaryButton(title: "完成", icon: "checkmark", expand: true) {
                finish()
            }
            .accessibilityLabel("完成 MusicFree 插件导入")

            HStack {
                Spacer(minLength: 0)
                smallAction("继续导入", icon: "plus") {
                    resetOutcome()
                }
                .accessibilityLabel("继续导入 MusicFree 音源")
                Spacer(minLength: 0)
            }
        }
        .padding(16)
        .lxCard(radius: 24, color: LXPalette.card.opacity(0.94), shadow: false)
    }

    private func importResultRow(_ entry: MusicFreeImportResultEntry) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(
                systemName: entry.succeeded
                    ? "checkmark.circle.fill"
                    : "exclamationmark.triangle.fill"
            )
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(entry.succeeded ? LXPalette.success : LXPalette.danger)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(entryTitle(entry))
                        .font(LXFont.caption(12, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    if entry.replacedExisting {
                        CapsuleTag(
                            text: "已替换",
                            icon: "arrow.triangle.2.circlepath",
                            tint: LXPalette.warning
                        )
                    }
                }

                if let meta = entryMeta(entry) {
                    Text(meta)
                        .font(LXFont.caption(10))
                        .foregroundStyle(LXPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let url = entry.url, !url.isEmpty {
                    Text(url)
                        .font(LXFont.caption(10))
                        .foregroundStyle(LXPalette.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                if !entry.succeeded, let message = entry.message, !message.isEmpty {
                    Text(AppLocalization.string(message))
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.danger)
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(resultAccessibilityLabel(entry))
    }

    private func resultSummary(_ result: MusicFreeSubscriptionImportResult) -> String {
        var summary = String(
            localized: "共 \(result.totalCount) 个插件，成功 \(result.succeededCount) 个，失败 \(result.failedCount) 个"
        )
        if result.replacedCount > 0 {
            summary += String(
                localized: "，其中 \(result.replacedCount) 个替换了现有插件"
            )
        }
        return summary
    }

    private func entryTitle(_ entry: MusicFreeImportResultEntry) -> String {
        let label = entry.label.lxTrimmed
        if !label.isEmpty { return label }
        if let name = entry.name?.lxTrimmed, !name.isEmpty { return name }
        if let url = entry.url?.lxTrimmed, !url.isEmpty { return url }
        return String(localized: "未命名插件")
    }

    private func entryMeta(_ entry: MusicFreeImportResultEntry) -> String? {
        var parts: [String] = []
        if let platform = entry.platform?.lxTrimmed, !platform.isEmpty {
            parts.append(platform)
        }
        if let version = entry.version?.lxTrimmed, !version.isEmpty {
            parts.append("v\(version)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func resultAccessibilityLabel(_ entry: MusicFreeImportResultEntry) -> String {
        var parts = [
            entryTitle(entry),
            entry.succeeded ? String(localized: "成功") : String(localized: "失败")
        ]
        if entry.replacedExisting {
            parts.append(String(localized: "已替换现有插件"))
        }
        if !entry.succeeded, let message = entry.message, !message.isEmpty {
            parts.append(message)
        }
        return parts.joined(separator: "，")
    }

    // MARK: Actions

    private func importSubscriptionFromURL() {
        guard !isLoading else { return }
        guard let url = httpURL(from: subscriptionURL) else {
            errorMessage = String(localized: "请输入有效的 http 或 https 链接。")
            return
        }
        Haptic.light()
        beginLoading("正在下载订阅并逐个导入插件…")
        Task { @MainActor in
            defer { finishLoading() }
            do {
                let result = try await musicFreeSources.importSubscription(from: url)
                present(result)
            } catch is CancellationError {
                // The sheet went away while the import ran.
            } catch {
                fail(error)
            }
        }
    }

    private func importPluginFromURL() {
        guard !isLoading else { return }
        guard let url = httpURL(from: pluginURL) else {
            errorMessage = String(localized: "请输入有效的 http 或 https 链接。")
            return
        }
        Haptic.light()
        beginLoading("正在下载、校验并初始化插件…")
        Task { @MainActor in
            defer { finishLoading() }
            do {
                let record = try await musicFreeSources.importScript(from: url)
                present(record)
            } catch is CancellationError {
                // The sheet went away while the import ran.
            } catch {
                fail(error)
            }
        }
    }

    private func importPastedText() {
        let text = pastedText
        guard !text.lxTrimmed.isEmpty else {
            errorMessage = String(localized: "请先粘贴 MusicFree 订阅 JSON 或插件脚本。")
            return
        }
        importText(text)
    }

    private func importText(_ text: String) {
        guard !isLoading else { return }
        switch MusicFreeContentDetector.kind(of: text) {
        case .subscription:
            importSubscriptionText(text)
        case .plugin:
            importPluginText(text)
        case .none:
            // The detector is intentionally conservative, so let the core
            // validator decide when the shape is unclear. JSON tries the
            // subscription path; everything else is treated as a plugin.
            if text.lxTrimmed.hasPrefix("{") || text.lxTrimmed.hasPrefix("[") {
                importSubscriptionText(text)
            } else {
                importPluginText(text)
            }
        }
    }

    private func importSubscriptionText(_ text: String) {
        Haptic.light()
        beginLoading("正在导入订阅中的插件…")
        Task { @MainActor in
            defer { finishLoading() }
            do {
                let result = try await musicFreeSources.importSubscription(jsonText: text)
                present(result)
            } catch is CancellationError {
                // The sheet went away while the import ran.
            } catch {
                fail(error)
            }
        }
    }

    private func importPluginText(_ text: String) {
        Haptic.light()
        beginLoading("正在校验并初始化插件…")
        Task { @MainActor in
            defer { finishLoading() }
            do {
                let record = try await musicFreeSources.importScript(text: text)
                present(record)
            } catch is CancellationError {
                // The sheet went away while the import ran.
            } catch {
                fail(error)
            }
        }
    }

    private func handleFileSelection(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            if (error as NSError).code == NSUserCancelledError { return }
            errorMessage = String(
                localized: "无法选择文件：\(error.localizedDescription)"
            )
        case .success(let urls):
            guard let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
            }
            do {
                let data = try Data(contentsOf: url)
                guard data.count <= MusicFreeSourceManager.maxScriptBytes else {
                    errorMessage = String(localized: "文件过大（最多 4 MB）。")
                    return
                }
                guard let text = String(data: data, encoding: .utf8) else {
                    errorMessage = String(localized: "文件不是有效的 UTF-8 文本。")
                    return
                }
                if text.lxTrimmed.isEmpty {
                    errorMessage = String(localized: "文件内容为空。")
                    return
                }
                importText(text)
            } catch {
                errorMessage = String(
                    localized: "读取文件失败：\(error.localizedDescription)"
                )
            }
        }
    }

    private func pasteClipboardURL(into binding: Binding<String>) {
        guard let text = UIPasteboard.general.string, !text.isBlank else {
            errorMessage = String(localized: "剪贴板里没有可用的链接。")
            return
        }
        binding.wrappedValue = text.lxTrimmed
        errorMessage = nil
        Haptic.light()
    }

    private func pastePastedText() {
        guard let text = UIPasteboard.general.string, !text.isBlank else {
            errorMessage = String(localized: "剪贴板里没有可用的订阅或脚本内容。")
            return
        }
        pastedText = text
        errorMessage = nil
        Haptic.light()
    }

    private func httpURL(from raw: String) -> URL? {
        let trimmed = raw.lxTrimmed
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }

    private func beginLoading(_ text: String) {
        isLoading = true
        progressText = text
        errorMessage = nil
    }

    private func finishLoading() {
        isLoading = false
        progressText = ""
    }

    private func present(_ result: MusicFreeSubscriptionImportResult) {
        subscriptionResult = result
        importedPlugin = nil
        if result.succeededCount > 0 {
            sourceHealth.startCheckAll()
        }
        if result.failedCount == 0 {
            Haptic.success()
        } else {
            Haptic.warning()
        }
    }

    private func present(_ record: MusicFreeSourceRecord) {
        importedPlugin = record
        subscriptionResult = nil
        sourceHealth.startCheckSource(
            kind: .musicFree,
            sourceID: record.id.uuidString
        )
        Haptic.success()
    }

    private func fail(_ error: Error) {
        Haptic.warning()
        errorMessage = error.localizedDescription
    }

    private func resetOutcome() {
        subscriptionResult = nil
        importedPlugin = nil
        errorMessage = nil
    }

    private func finish() {
        if let result = subscriptionResult {
            if result.failedCount == 0 {
                app.showToast(
                    String(
                        localized: "已从 MusicFree 订阅导入 \(result.succeededCount) 个插件"
                    ),
                    icon: MusicFreeBrand.symbol
                )
            } else {
                app.showToast(
                    String(
                        localized: "MusicFree 订阅导入完成：成功 \(result.succeededCount) 个，失败 \(result.failedCount) 个"
                    ),
                    icon: "exclamationmark.triangle"
                )
            }
        } else if let record = importedPlugin {
            app.showToast(
                String(localized: "已导入 MusicFree 插件「\(record.displayName)」"),
                icon: MusicFreeBrand.symbol
            )
        }
        dismiss()
    }
}

// MARK: - Helpers

/// Shared "platform · vX · author" line used by cards and the import summary.
private func musicFreeMetadataSummary(
    platform: String,
    version: String,
    author: String
) -> String {
    var parts: [String] = []
    let trimmedPlatform = platform.lxTrimmed
    if !trimmedPlatform.isEmpty { parts.append(trimmedPlatform) }
    let trimmedVersion = version.lxTrimmed
    if !trimmedVersion.isEmpty { parts.append("v\(trimmedVersion)") }
    let trimmedAuthor = author.lxTrimmed
    if !trimmedAuthor.isEmpty { parts.append(trimmedAuthor) }
    return parts.isEmpty ? String(localized: "未提供插件信息") : parts.joined(separator: " · ")
}
