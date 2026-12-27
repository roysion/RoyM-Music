import SwiftUI

struct LXSourcesView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var lxSources: LXSourceManager

    @State private var showImport = false
    @State private var pendingDeletion: LXScriptItem?

    var body: some View {
        ZStack {
            AuroraBackground()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    introCard

                    if lxSources.items.isEmpty {
                        EmptyStateView(
                            icon: "curlybraces",
                            title: "还没有 JS 音源",
                            message: "导入兼容洛雪协议的 .js 自定义源，应用会用内置的五平台搜索提供歌曲，再由脚本解析播放地址。支持一次选择多个文件批量导入。",
                            actionTitle: "导入 JS 音源",
                            action: { showImport = true }
                        )
                    } else {
                        SectionHeader(
                            title: "已导入脚本",
                            subtitle: "列表顺序决定播放地址解析时的尝试优先级"
                        )

                        ForEach(Array(lxSources.items.enumerated()), id: \.element.id) { index, item in
                            LXScriptCard(
                                item: item,
                                priority: index + 1,
                                isFirst: index == 0,
                                isLast: index == lxSources.items.count - 1,
                                onDelete: { pendingDeletion = item }
                            )
                        }
                    }

                    Text("脚本在本地 JavaScriptCore 中运行，可以向其声明的音源地址发起网络请求。请只导入可信来源的脚本。当前版本仅使用脚本解析播放地址，暂不提供脚本歌词。若脚本可以搜索却无法播放，通常是脚本自己的远程解析服务已失效，请尝试更新脚本或更换其他音源。")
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
        }
        .navigationTitle("洛雪 JS 音源")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Haptic.light()
                    showImport = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 17, weight: .semibold))
                }
                .accessibilityLabel("导入 JS 音源")
            }
        }
        .sheet(isPresented: $showImport) {
            AddLXSourceView()
        }
        .confirmationDialog(
            "删除 JS 音源？",
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                    if let item = pendingDeletion {
                        lxSources.delete(item.id)
                        app.showToast(
                            String(localized: "已删除 JS 音源「\(item.record.metadata.name)」"),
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
                Text("将删除「\(item.record.metadata.name)」及其运行环境。")
            }
        }
    }

    private var introCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                SourceIcon(symbol: "curlybraces", tint: LXPalette.warning, size: 46)
                VStack(alignment: .leading, spacing: 4) {
                    Text("用现成的洛雪脚本扩展曲库")
                        .font(LXFont.body(16, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                    Text("脚本只负责把歌曲转换成播放地址；歌曲搜索由应用内置的酷我、酷狗、QQ音乐、网易云音乐和咪咕音乐接口完成。")
                        .font(LXFont.caption(12))
                        .foregroundStyle(LXPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .lineSpacing(3)
                }
            }

            let platforms = lxSources.availablePlatforms
            if !platforms.isEmpty {
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(platforms, id: \.self) { platform in
                        CapsuleTag(
                            text: platform.shortTitle,
                            icon: platform.symbolName,
                            tint: LXPalette.textSecondary
                        )
                    }
                }
            }
        }
        .padding(16)
        .lxGlass(radius: 26)
    }
}

private struct LXScriptCard: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var lxSources: LXSourceManager
    @EnvironmentObject private var app: AppModel

    let item: LXScriptItem
    let priority: Int
    let isFirst: Bool
    let isLast: Bool
    let onDelete: () -> Void

    private var platforms: [LXScriptPlatformSupport] {
        item.supportedPlatformSupports
    }

    private var isRemoteSource: Bool {
        item.isRemoteSource
    }

    private var isBusy: Bool {
        item.isRefreshing || item.isCheckingForUpdates || item.state == .initializing
    }

    private var hasAvailableUpdate: Bool {
        item.updateCheck?.isUpdateAvailable == true
    }

    private var updateActionTitle: String {
        isRemoteSource
            ? String(localized: "更新配置并重新初始化")
            : String(localized: "重新初始化")
    }

    private var updateMenuTitle: String {
        if let check = item.updateCheck, check.isUpdateAvailable {
            return String(localized: "检查更新（发现 v\(check.latestMetadata.version)）")
        }
        return String(localized: "检查更新")
    }

    private var checkUpdatesActionTitle: String {
        if item.updateCheckFailure != nil {
            return String(localized: "重试检查更新")
        }
        if item.updateCheck != nil {
            return String(localized: "重新检查")
        }
        return String(localized: "检查更新")
    }

    private var inlineRetryTitle: String {
        isRemoteSource
            ? String(localized: "重新获取远程配置")
            : String(localized: "重新初始化")
    }

    private var sourceTypeLabel: String {
        isRemoteSource
            ? String(localized: "远程配置")
            : String(localized: "本地脚本")
    }

    private var platformsHint: String {
        if item.isRefreshing {
            return String(localized: "正在更新配置…")
        }
        if case .failed = item.state {
            return String(localized: "初始化失败，未能读取支持的平台")
        }
        if item.state == .initializing {
            return String(localized: "正在读取支持的平台…")
        }
        if !item.record.enabled {
            return String(localized: "启用后显示支持的平台")
        }
        return String(localized: "尚未初始化，暂未读取支持的平台")
    }

    private var lastInitializationText: String? {
        guard let result = item.lastInitialization else { return nil }
        let outcome = result.succeeded
            ? String(localized: "成功")
            : String(localized: "失败")
        let time = result.date.formatted(date: .abbreviated, time: .shortened)
        return String(localized: "上次初始化\(outcome) · \(time)")
    }

    private var lastInitializationColor: Color {
        item.lastInitialization?.succeeded == true ? LXPalette.textTertiary : LXPalette.warning
    }

    private var importDateText: String {
        item.record.addedAt.formatted(date: .abbreviated, time: .omitted)
    }

    private var status: (label: String, icon: String, tint: Color) {
        if item.isRefreshing {
            return (String(localized: "正在更新配置…"), "arrow.down.circle", LXPalette.warning)
        }
        if case .failed = item.state {
            return (String(localized: "初始化失败"), "exclamationmark.triangle.fill", LXPalette.danger)
        }
        if item.state == .initializing {
            return (String(localized: "初始化中…"), "arrow.triangle.2.circlepath", LXPalette.warning)
        }
        if !item.record.enabled {
            return (String(localized: "已停用"), "pause.circle.fill", LXPalette.textTertiary)
        }
        if item.state == .idle {
            return (String(localized: "等待初始化"), "clock", LXPalette.textSecondary)
        }
        return (String(localized: "就绪"), "checkmark.circle.fill", LXPalette.success)
    }

    private var failureMessage: String? {
        if case .failed(let message) = item.state { return message }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                SourceIcon(symbol: "curlybraces", tint: LXPalette.warning, size: 46)
                    .opacity(item.record.enabled ? 1 : 0.5)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(item.record.metadata.name)
                            .font(LXFont.body(16, weight: .semibold))
                            .foregroundStyle(LXPalette.textPrimary)
                            .lineLimit(1)

                        Text("P\(priority)")
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .foregroundStyle(LXPalette.textTertiary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(LXPalette.textTertiary.opacity(0.12)))
                    }

                    HStack(spacing: 6) {
                        Text("v\(item.record.metadata.version)")
                            .font(LXFont.caption(11, weight: .semibold))
                            .foregroundStyle(LXPalette.textSecondary)
                        if !item.record.metadata.author.isEmpty {
                            Text("· \(item.record.metadata.author)")
                                .font(LXFont.caption(11))
                                .foregroundStyle(LXPalette.textTertiary)
                                .lineLimit(1)
                        }
                    }

                    HStack(spacing: 8) {
                        CapsuleTag(
                            text: status.label,
                            icon: status.icon,
                            tint: status.tint,
                            filled: true
                        )
                        if !item.isRefreshing {
                            CapsuleTag(
                                text: sourceTypeLabel,
                                icon: isRemoteSource ? "link" : "doc.text",
                                tint: LXPalette.textTertiary
                            )
                        }
                        if hasAvailableUpdate, !item.isRefreshing {
                            CapsuleTag(
                                text: String(localized: "有更新"),
                                icon: "arrow.down.circle.fill",
                                tint: LXPalette.warning,
                                filled: true
                            )
                        }
                        if isBusy {
                            ProgressView()
                                .tint(LXPalette.textSecondary)
                                .scaleEffect(0.65)
                        }
                    }

                    if let lastInitializationText {
                        Text(lastInitializationText)
                            .font(LXFont.caption(10))
                            .foregroundStyle(lastInitializationColor)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Text("\(item.scriptSizeLabel) · 导入于 \(importDateText)")
                        .font(LXFont.caption(10))
                        .foregroundStyle(LXPalette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                VStack(spacing: 12) {
                    Toggle(
                        "",
                        isOn: Binding(
                            get: {
                                lxSources.items.first(where: { $0.id == item.id })?.record.enabled
                                    ?? item.record.enabled
                            },
                            set: { newValue in
                                guard newValue != item.record.enabled else { return }
                                Haptic.selection()
                                lxSources.setEnabled(newValue, for: item.id)
                            }
                        )
                    )
                    .labelsHidden()
                    .tint(settings.settings.accent.primary)
                    .scaleEffect(0.85)
                    .accessibilityLabel(
                        item.record.enabled
                            ? String(localized: "停用 JS 音源 \(item.record.metadata.name)")
                            : String(localized: "启用 JS 音源 \(item.record.metadata.name)")
                    )

                    Menu {
                        Button {
                            lxSources.move(item.id, by: -1)
                        } label: {
                            Label("提高优先级", systemImage: "arrow.up")
                        }
                        .disabled(isFirst)

                        Button {
                            lxSources.moveToTop(item.id)
                        } label: {
                            Label("置顶优先级", systemImage: "arrow.up.to.line")
                        }
                        .disabled(isFirst)

                        Button {
                            lxSources.move(item.id, by: 1)
                        } label: {
                            Label("降低优先级", systemImage: "arrow.down")
                        }
                        .disabled(isLast)

                        Divider()

                        if isRemoteSource {
                            Button {
                                runCheckForUpdates()
                            } label: {
                                Label(
                                    updateMenuTitle,
                                    systemImage: "arrow.triangle.2.circlepath"
                                )
                            }
                            .disabled(isBusy)

                            Divider()
                        }

                        Button {
                            runPrimaryAction()
                        } label: {
                            Label(
                                updateActionTitle,
                                systemImage: isRemoteSource
                                    ? "arrow.down.circle"
                                    : "arrow.clockwise"
                            )
                        }
                        .disabled(isBusy)

                        Divider()

                        Button(role: .destructive, action: onDelete) {
                            Label("删除 JS 音源", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(LXPalette.textTertiary)
                            .frame(width: 30, height: 26)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(
                        String(localized: "\(item.record.metadata.name) 更多操作")
                    )
                }
            }

            if !item.record.metadata.description.isEmpty {
                Text(item.record.metadata.description)
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(2)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("支持平台")
                    .font(LXFont.caption(10, weight: .semibold))
                    .foregroundStyle(LXPalette.textTertiary)

                if platforms.isEmpty {
                    Text(platformsHint)
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    FlowLayout(spacing: 6, lineSpacing: 6) {
                        ForEach(platforms) { support in
                            CapsuleTag(
                                text: "\(support.platform.shortTitle) \(support.qualityLabel)",
                                icon: support.platform.symbolName,
                                tint: LXPalette.textSecondary
                            )
                        }
                    }
                    .opacity(item.record.enabled ? 1 : 0.6)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(
                        String(
                            localized: "支持平台：\(platforms.map { "\($0.platform.title)（\($0.qualities.map { $0.shortLabel }.joined(separator: "/"))）" }.joined(separator: "、"))"
                        )
                    )
                }
            }

            if isRemoteSource {
                updateCheckSection
            }

            if let sourceURL = item.record.sourceURL, !sourceURL.isEmpty {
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

            if let playbackError = item.lastPlaybackError, item.state == .ready, item.record.enabled {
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
                Text(AppLocalization.string(failureMessage))
                    .font(LXFont.caption(11))
                    .foregroundStyle(LXPalette.danger)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)

                if item.record.enabled {
                    inlineRetryButton
                }
            }

            if let refreshFailure = item.lastRefreshFailure {
                Text(String(localized: "更新配置失败：\(refreshFailure)"))
                    .font(LXFont.caption(11))
                    .foregroundStyle(LXPalette.danger)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)

                if item.record.enabled {
                    inlineRetryButton
                }
            }
        }
        .padding(16)
        // Repeated cards use a cheap translucent fill instead of a live
        // material + shadow, which keeps long lists and scrolling responsive.
        .lxCard(
            radius: 26,
            color: LXPalette.card.opacity(0.94),
            shadow: false
        )
        .opacity(item.record.enabled ? 1 : 0.72)
    }

    @ViewBuilder
    private var updateCheckSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: updateCheckIcon)
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    Text(updateCheckMessage)
                        .font(LXFont.caption(11, weight: hasAvailableUpdate ? .semibold : .regular))
                        .foregroundStyle(updateCheckColor)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail = updateCheckDetail {
                        Text(detail)
                            .font(LXFont.caption(10))
                            .foregroundStyle(LXPalette.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 4)

                if item.isCheckingForUpdates {
                    ProgressView()
                        .tint(LXPalette.textSecondary)
                        .scaleEffect(0.6)
                } else if !isBusy {
                    Button {
                        Haptic.light()
                        runCheckForUpdates()
                    } label: {
                        Text(checkUpdatesActionTitle)
                            .font(LXFont.caption(11, weight: .semibold))
                            .foregroundStyle(LXPalette.textSecondary)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            if hasAvailableUpdate, !isBusy {
                compactActionButton(
                    title: updateActionTitle,
                    icon: "arrow.down.circle",
                    action: runPrimaryAction
                )
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var updateCheckIcon: String {
        if item.isRefreshing { return "arrow.down.circle" }
        if item.isCheckingForUpdates { return "arrow.triangle.2.circlepath" }
        if hasAvailableUpdate { return "arrow.down.circle.fill" }
        if item.updateCheckFailure != nil { return "exclamationmark.triangle.fill" }
        if item.updateCheck != nil { return "checkmark.circle.fill" }
        return "arrow.triangle.2.circlepath"
    }

    private var updateCheckMessage: String {
        if item.isRefreshing {
            return String(localized: "正在更新配置…")
        }
        if item.isCheckingForUpdates {
            return String(localized: "正在检查更新…")
        }
        if let check = item.updateCheck {
            return updateCheckSummary(check)
        }
        if let failure = item.updateCheckFailure {
            return String(localized: "检查更新失败：\(failure)")
        }
        return String(localized: "尚未检查更新")
    }

    private var updateCheckColor: Color {
        if item.isRefreshing { return LXPalette.warning }
        if hasAvailableUpdate { return LXPalette.warning }
        if item.updateCheckFailure != nil { return LXPalette.danger }
        return LXPalette.textSecondary
    }

    private var updateCheckDetail: String? {
        guard !item.isRefreshing, let check = item.updateCheck else { return nil }
        let time = check.checkedAt.formatted(date: .omitted, time: .shortened)
        if check.nameChanged {
            return String(
                localized: "远程名称「\(check.latestMetadata.name)」 · 远程大小 \(check.latestScriptSizeLabel) · 检查于 \(time)"
            )
        }
        return String(localized: "远程大小 \(check.latestScriptSizeLabel) · 检查于 \(time)")
    }

    private func updateCheckSummary(_ check: LXScriptUpdateCheck) -> String {
        let currentVersion = item.record.metadata.version
        let latestVersion = check.latestMetadata.version
        switch check.versionRelation {
        case .newer:
            return String(localized: "发现新版本：当前 v\(currentVersion) → 最新 v\(latestVersion)")
        case .same:
            if check.scriptChanged {
                return String(localized: "脚本内容有变化（版本仍为 v\(latestVersion)）")
            }
            return String(localized: "已是最新版本 v\(latestVersion)")
        case .older:
            return String(localized: "远程版本 v\(latestVersion) 低于当前 v\(currentVersion)，无需更新")
        }
    }

    private var inlineRetryButton: some View {
        compactActionButton(
            title: item.isRefreshing
                ? String(localized: "正在更新配置…")
                : inlineRetryTitle,
            icon: isRemoteSource ? "arrow.down.circle" : "arrow.clockwise",
            showsProgress: item.isRefreshing,
            action: runPrimaryAction
        )
    }

    private func compactActionButton(
        title: String,
        icon: String,
        showsProgress: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            Haptic.light()
            action()
        } label: {
            HStack(spacing: 5) {
                if showsProgress {
                    ProgressView()
                        .tint(LXPalette.textPrimary)
                        .scaleEffect(0.6)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 10, weight: .bold))
                }
                Text(title)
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
    }

    private func runPrimaryAction() {
        if !isRemoteSource {
            lxSources.retryInitialization(for: item.id)
            return
        }
        Task { @MainActor in
            do {
                let record = try await lxSources.refreshFromRemote(for: item.id)
                Haptic.success()
                app.showToast(
                    String(
                        localized: "已更新 JS 音源「\(record.metadata.name)」v\(record.metadata.version)"
                    ),
                    icon: "arrow.down.circle"
                )
            } catch is CancellationError {
                // The item was deleted or replaced while its update ran.
            } catch {
                Haptic.warning()
                app.showToast(
                    String(localized: "更新配置失败：\(error.localizedDescription)"),
                    icon: "exclamationmark.triangle"
                )
            }
        }
    }

    private func runCheckForUpdates() {
        guard isRemoteSource else { return }
        Task { @MainActor in
            do {
                let check = try await lxSources.checkForRemoteUpdate(for: item.id)
                if check.isUpdateAvailable {
                    Haptic.success()
                    app.showToast(
                        String(localized: "发现新版本 v\(check.latestMetadata.version)"),
                        icon: "arrow.down.circle"
                    )
                } else {
                    Haptic.light()
                    app.showToast(
                        String(localized: "已是最新版本 v\(item.record.metadata.version)"),
                        icon: "checkmark.circle"
                    )
                }
            } catch is CancellationError {
                // The item was deleted or replaced while its check ran.
            } catch LXSourceUpdateCheckError.alreadyInProgress {
                // A check or update is already running; ignore a repeated tap.
            } catch {
                Haptic.warning()
                app.showToast(
                    String(localized: "检查更新失败：\(error.localizedDescription)"),
                    icon: "exclamationmark.triangle"
                )
            }
        }
    }
}
