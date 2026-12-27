import SwiftUI

struct SourcesView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var lxSources: LXSourceManager
    @EnvironmentObject private var musicFreeSources: MusicFreeSourceManager

    @State private var showAddSource = false
    @State private var showAddLXSource = false
    @State private var showMusicFreeSources = false
    @State private var showGuide = false
    @State private var pendingDeletion: MusicSourceConfig?
    @State private var showBuiltinRemovalConfirm = false

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    header
                    lxSourcesCard
                    musicFreeSourcesCard
                    autoRouteCard

                    if registry.sources.isEmpty {
                        EmptyStateView(
                            icon: "curlybraces",
                            title: "还没有 JSON 音源",
                            message: "JSON 音源适合接入自定义音乐 API；如果要使用现成的洛雪 JS 或 MusicFree 音源，请使用上方的对应入口。",
                            actionTitle: "添加 JSON 音源",
                            action: { showAddSource = true }
                        )
                    } else {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            SectionHeader(
                                title: "我的音源",
                                subtitle: registry.sources.count > 1 ? "长按或点击卡片菜单可调整优先级" : nil
                            )

                            ForEach(Array(registry.sources.enumerated()), id: \.element.id) { index, source in
                                sourceCard(source, index: index)
                            }
                        }
                    }

                    if registry.isBuiltinSourceEnabled {
                        builtinCard
                    } else {
                        restoreBuiltinCard
                    }

                    Button {
                        Haptic.light()
                        showGuide = true
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "doc.text")
                                .font(.system(size: 13, weight: .semibold))
                            Text("JSON 音源格式与自动选路说明")
                                .font(LXFont.caption(12, weight: .semibold))
                        }
                        .foregroundStyle(LXPalette.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                    }
                    .buttonStyle(.plain)

                    Text("JSON 音源由你自行配置；洛雪 JS 与 MusicFree 音源为社区自定义脚本，请只添加你有权使用的音源，并遵守当地法律与版权规定。")
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.textTertiary)
                        .lineSpacing(4)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 8)
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 26)
            }
            .scrollIndicators(.hidden)
            .background(Color.clear)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $showMusicFreeSources) {
                MusicFreeSourcesView()
            }
            .sheet(isPresented: $showAddSource) {
                AddSourceView()
            }
            .sheet(isPresented: $showAddLXSource) {
                AddLXSourceView()
            }
            .sheet(isPresented: $showGuide) {
                SourceGuideView()
            }
            .confirmationDialog(
                "删除音源？",
                isPresented: Binding(
                    get: { pendingDeletion != nil },
                    set: { if !$0 { pendingDeletion = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("删除", role: .destructive) {
                    if let source = pendingDeletion {
                        registry.delete(source.id)
                        app.showToast(
                            String(localized: "已删除音源「\(source.name)」"),
                            icon: "trash"
                        )
                    }
                    pendingDeletion = nil
                }
                Button("取消", role: .cancel) {
                    pendingDeletion = nil
                }
            } message: {
                if let source = pendingDeletion {
                    Text("将删除「\(source.name)」的配置、线路和测速数据。已收藏或加入歌单的歌曲将无法从该音源播放。")
                }
            }
            .alert(
                "删除内置示例音源？",
                isPresented: $showBuiltinRemovalConfirm
            ) {
                Button("删除示例音源", role: .destructive) {
                    Haptic.light()
                    registry.removeBuiltinSource()
                    app.showToast(String(localized: "已删除内置示例音源"), icon: "trash")
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("删除后，示例曲目不再出现在搜索、首页推荐和歌单选择器中。已有收藏或歌单中的示例曲目仍会保留，可随时恢复。")
            }
            .task {
                await registry.refreshHealth()
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("音源")
                    .font(LXFont.display(30))
                    .foregroundStyle(LXPalette.textPrimary)
                Text("JSON / 洛雪 JS / MusicFree 音源 · 自动选路 · 失败切换")
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
            }
            Spacer(minLength: 4)
            Menu {
                Button {
                    showAddSource = true
                } label: {
                    Label("添加 JSON 音源", systemImage: "curlybraces")
                }
                Button {
                    showAddLXSource = true
                } label: {
                    Label("导入洛雪 JS 音源", systemImage: "chevron.left.forwardslash.chevron.right")
                }
                Button {
                    showMusicFreeSources = true
                } label: {
                    Label("导入 / 管理 MusicFree 音源", systemImage: MusicFreeBrand.symbol)
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(LXPalette.card.opacity(0.72)))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8))
            }
            .accessibilityLabel("添加或导入音源")
        }
    }

    // MARK: - LX JS sources

    private var lxSourcesCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            NavigationLink {
                LXSourcesView()
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    SourceIcon(symbol: "curlybraces", tint: LXPalette.warning, size: 46)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("洛雪 JS 音源")
                                .font(LXFont.body(16, weight: .semibold))
                                .foregroundStyle(LXPalette.textPrimary)
                            CapsuleTag(
                                text: "自定义脚本",
                                icon: "chevron.left.forwardslash.chevron.right",
                                tint: LXPalette.warning
                            )
                        }
                        Text("导入现成的 .js 自定义源，搜索由内置五平台接口提供，播放地址由脚本解析。")
                            .font(LXFont.caption(12))
                            .foregroundStyle(LXPalette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .lineSpacing(2)
                        Text(lxSummary)
                            .font(LXFont.caption(11, weight: .semibold))
                            .foregroundStyle(LXPalette.textTertiary)
                            .lineLimit(2)
                    }

                    Spacer(minLength: 4)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(LXPalette.textTertiary)
                        .padding(.top, 8)
                }
            }
            .buttonStyle(.plain)

            Button {
                Haptic.light()
                showAddLXSource = true
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 13, weight: .semibold))
                    Text("导入 JS 音源")
                        .font(LXFont.caption(12, weight: .semibold))
                    Spacer(minLength: 4)
                    Text("链接 / 粘贴 / 文件 · 支持批量")
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.textTertiary)
                }
                .foregroundStyle(LXPalette.textPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Capsule().fill(LXPalette.card.opacity(0.72)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8))
            }
            .buttonStyle(PressableButtonStyle(scale: 0.97))
            .accessibilityLabel("导入洛雪 JS 音源")
        }
        .padding(16)
        .lxGlass(radius: 28)
    }

    private var lxSummary: String {
        guard !lxSources.items.isEmpty else {
            return String(localized: "尚未导入脚本")
        }
        if lxSources.enabledScriptCount == 0 {
            return String(localized: "\(lxSources.scriptCount) 个脚本 · 已全部停用")
        }
        let available = lxSources.availablePlatforms.count
        let failedCount = lxSources.items.filter {
            if case .failed = $0.state { return true }
            return false
        }.count
        if available == 0,
           lxSources.items.contains(where: { $0.state == .initializing }) {
            return String(localized: "正在初始化脚本…")
        }
        if available == 0, failedCount > 0 {
            return String(
                localized: "\(lxSources.scriptCount) 个脚本 · \(failedCount) 个初始化失败"
            )
        }
        if failedCount > 0 {
            return String(
                localized: "\(lxSources.scriptCount) 个脚本 · \(available) 个平台可用 · \(failedCount) 个初始化失败"
            )
        }
        return String(
            localized: "\(lxSources.scriptCount) 个脚本 · \(available) 个平台可用"
        )
    }

    // MARK: - MusicFree sources

    private var musicFreeSourcesCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            NavigationLink {
                MusicFreeSourcesView()
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    SourceIcon(symbol: MusicFreeBrand.symbol, tint: MusicFreeBrand.tint, size: 46)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("MusicFree 音源")
                                .font(LXFont.body(16, weight: .semibold))
                                .foregroundStyle(LXPalette.textPrimary)
                            CapsuleTag(
                                text: "订阅 / 插件",
                                icon: "shippingbox",
                                tint: MusicFreeBrand.tint
                            )
                        }
                        Text("导入 MusicFree 订阅或插件，像内置音源一样搜索；播放地址由插件在本地解析。")
                            .font(LXFont.caption(12))
                            .foregroundStyle(LXPalette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .lineSpacing(2)
                        Text(musicFreeSummary)
                            .font(LXFont.caption(11, weight: .semibold))
                            .foregroundStyle(LXPalette.textTertiary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 4)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(LXPalette.textTertiary)
                        .padding(.top, 8)
                }
            }
            .buttonStyle(.plain)

            NavigationLink {
                MusicFreeSourcesView()
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 13, weight: .semibold))
                    Text("导入 / 管理 MusicFree 音源")
                        .font(LXFont.caption(12, weight: .semibold))
                    Spacer(minLength: 4)
                    Text("订阅链接 / 插件 / 粘贴 / 文件")
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.textTertiary)
                }
                .foregroundStyle(LXPalette.textPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Capsule().fill(LXPalette.card.opacity(0.72)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8))
            }
            .buttonStyle(PressableButtonStyle(scale: 0.97))
            .accessibilityLabel("导入或管理 MusicFree 音源")
        }
        .padding(16)
        .lxGlass(radius: 28)
    }

    private var musicFreeSummary: String {
        let total = musicFreeSources.sourceCount
        guard total > 0 else {
            return String(localized: "尚未导入 MusicFree 订阅或插件")
        }
        let ready = musicFreeSources.readySourceCount
        let failed = musicFreeSources.failedSourceCount
        return String(localized: "\(total) 个插件 · \(ready) 个就绪 · \(failed) 个失败")
    }

    // MARK: - Auto route

    private var autoRouteCard: some View {
        let summary = registry.healthSummary
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                SourceIcon(symbol: "bolt.fill", tint: settings.settings.accent.primary, size: 46)

                VStack(alignment: .leading, spacing: 4) {
                    Text("自动最优线路")
                        .font(LXFont.body(16, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                    Text("自动测速并优先使用最快线路；请求失败时自动切换到下一条线路，同一首歌还会尝试备用音源。")
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .lineSpacing(2)
                }

                Spacer(minLength: 4)

                Toggle("", isOn: $registry.autoRoute)
                    .labelsHidden()
                    .tint(settings.settings.accent.primary)
                    .accessibilityLabel("自动最优线路")
            }

            HStack(spacing: 8) {
                statTile(title: "JSON 音源", value: "\(summary.sourceCount)")
                statTile(
                    title: "可用线路",
                    value: summary.lineCount == 0 ? "—" : "\(summary.reachableCount)/\(summary.lineCount)"
                )
                statTile(
                    title: "平均延迟",
                    value: summary.averageLatencyMs.map { "\($0) ms" } ?? "—"
                )
            }

            HStack(spacing: 10) {
                Button {
                    Task { await registry.refreshHealth(force: true) }
                } label: {
                    HStack(spacing: 6) {
                        if registry.isTesting {
                            ProgressView()
                                .tint(LXPalette.textSecondary)
                                .scaleEffect(0.65)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        Text(
                            registry.isTesting
                                ? String(localized: "测速中…")
                                : String(localized: "重新测速")
                        )
                            .font(LXFont.caption(12, weight: .semibold))
                    }
                    .foregroundStyle(LXPalette.textPrimary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(LXPalette.card.opacity(0.72)))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8))
                }
                .buttonStyle(PressableButtonStyle(scale: 0.96))
                .disabled(registry.isTesting || summary.sourceCount == 0)
                .opacity(summary.sourceCount == 0 ? 0.45 : 1)

                Text(routeHint(summary))
                    .font(LXFont.caption(11))
                    .foregroundStyle(LXPalette.textTertiary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
        }
        .padding(16)
        .lxGlass(radius: 28)
    }

    private func statTile(title: String, value: String) -> some View {
        VStack(spacing: 5) {
            Text(value)
                .font(LXFont.title(19))
                .foregroundStyle(LXPalette.textPrimary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(AppLocalization.string(title))
                .font(LXFont.caption(10, weight: .medium))
                .foregroundStyle(LXPalette.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(LXPalette.card.opacity(0.45))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(LXPalette.stroke, lineWidth: 0.7)
        }
    }

    private func routeHint(_ summary: HealthSummary) -> String {
        if summary.sourceCount == 0 {
            return String(localized: "添加 JSON 音源后开始自动选路")
        }
        if registry.autoRoute {
            return String(
                localized: "当前按实测延迟自动排序线路。关闭后，可在音源详情中手动指定优先线路。"
            )
        }
        return String(localized: "自动选路已关闭，播放时优先使用你在音源详情中选择的线路。")
    }

    // MARK: - Source cards

    private func sourceCard(_ source: MusicSourceConfig, index: Int) -> some View {
        let enabled = registry.isEnabled(source.id)
        return HStack(alignment: .top, spacing: 10) {
            NavigationLink {
                SourceDetailView(sourceID: source.id)
            } label: {
                SourceCardMain(source: source, priority: index + 1, isEnabled: enabled)
            }
            .buttonStyle(.plain)

            VStack(spacing: 12) {
                Toggle(
                    "",
                    isOn: Binding(
                        get: { registry.isEnabled(source.id) },
                        set: { newValue in
                            guard newValue != registry.isEnabled(source.id) else { return }
                            Haptic.selection()
                            registry.toggleEnabled(source.id)
                        }
                    )
                )
                .labelsHidden()
                .tint(settings.settings.accent.primary)
                .scaleEffect(0.85)
                .accessibilityLabel(
                    enabled
                        ? String(localized: "停用音源 \(source.name)")
                        : String(localized: "启用音源 \(source.name)")
                )

                Menu {
                    Button {
                        registry.moveSource(id: source.id, by: -1)
                    } label: {
                        Label("提高优先级", systemImage: "arrow.up")
                    }
                    Button {
                        registry.moveSource(id: source.id, by: 1)
                    } label: {
                        Label("降低优先级", systemImage: "arrow.down")
                    }
                    Divider()
                    Button(role: .destructive) {
                        pendingDeletion = source
                    } label: {
                        Label("删除音源", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(LXPalette.textTertiary)
                        .frame(width: 30, height: 26)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("\(source.name) 更多操作")
            }
        }
        .padding(16)
        .lxCard(radius: 28, shadow: false)
        .contextMenu {
            Button {
                registry.moveSource(id: source.id, by: -1)
            } label: {
                Label("提高优先级", systemImage: "arrow.up")
            }
            Button {
                registry.moveSource(id: source.id, by: 1)
            } label: {
                Label("降低优先级", systemImage: "arrow.down")
            }
            Divider()
            Button(role: .destructive) {
                pendingDeletion = source
            } label: {
                Label("删除音源", systemImage: "trash")
            }
        }
    }

    private var builtinCard: some View {
        HStack(alignment: .top, spacing: 14) {
            SourceIcon(symbol: "sparkles", tint: Color(hex: "#FFB65C"), size: 50)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(AppLocalization.string(SourceRegistry.builtinSourceName))
                        .font(LXFont.body(16, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                        .lineLimit(1)
                    CapsuleTag(text: "内置", icon: "lock.fill", tint: LXPalette.warning)
                }

                Text(AppLocalization.string(SourceRegistry.builtinSourceSummary))
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 6) {
                    CapsuleTag(text: "8 首原创曲目", icon: "music.note", tint: LXPalette.success)
                    CapsuleTag(text: "离线可用", icon: "wifi.slash", tint: LXPalette.success)
                }
            }

            Spacer(minLength: 4)

            Menu {
                Button(role: .destructive) {
                    showBuiltinRemovalConfirm = true
                } label: {
                    Label("删除示例音源", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(LXPalette.textTertiary)
                    .frame(width: 30, height: 26)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("示例音源更多操作")
        }
        .padding(16)
        .lxGlass(radius: 28)
    }

    private var restoreBuiltinCard: some View {
        HStack(alignment: .top, spacing: 14) {
            SourceIcon(symbol: "arrow.uturn.backward.circle", tint: LXPalette.textSecondary, size: 44)

            VStack(alignment: .leading, spacing: 8) {
                Text("内置示例音源已删除")
                    .font(LXFont.body(15, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)
                Text("示例曲目不再出现在搜索、首页推荐和歌单选择器中。")
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    Haptic.light()
                    registry.restoreBuiltinSource()
                    app.showToast(String(localized: "已恢复内置示例音源"), icon: "sparkles")
                } label: {
                    Label("恢复示例音源", systemImage: "arrow.uturn.backward")
                        .font(LXFont.caption(12, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(LXPalette.card.opacity(0.72)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8))
                }
                .buttonStyle(PressableButtonStyle(scale: 0.96))
            }

            Spacer(minLength: 4)
        }
        .padding(16)
        .lxGlass(radius: 28)
    }
}

private struct SourceCardMain: View {
    @EnvironmentObject private var registry: SourceRegistry

    let source: MusicSourceConfig
    let priority: Int
    let isEnabled: Bool

    private struct HealthSummary {
        let reachable: Int
        let total: Int
        let average: Int?
        let checked: Bool
    }

    private var tint: Color {
        Color(hex: source.tintHex)
    }

    private var summary: HealthSummary {
        var reachable = 0
        var total = 0
        var latencies: [Int] = []
        var checked = false
        for mirror in source.mirrors where mirror.enabled {
            total += 1
            let state = registry.health(for: source.id, mirror: mirror)
            if state.status != .unknown { checked = true }
            if state.status == .reachable {
                reachable += 1
                if let latency = state.latencyMs { latencies.append(latency) }
            }
        }
        let average = latencies.isEmpty ? nil : latencies.reduce(0, +) / latencies.count
        return HealthSummary(
            reachable: reachable,
            total: total,
            average: average,
            checked: checked
        )
    }

    private func healthText(_ value: HealthSummary) -> String {
        guard isEnabled else { return String(localized: "已停用") }
        if !value.checked { return String(localized: "待测速") }
        if value.reachable == 0 { return String(localized: "线路不可用") }
        return String(localized: "\(value.reachable)/\(value.total) 条线路可用")
    }

    private func healthIcon(_ value: HealthSummary) -> String {
        guard isEnabled else { return "pause.circle.fill" }
        if !value.checked { return "clock" }
        if value.reachable == 0 { return "exclamationmark.triangle.fill" }
        return "checkmark.circle.fill"
    }

    private func healthTint(_ value: HealthSummary) -> Color {
        guard isEnabled else { return LXPalette.textTertiary }
        if !value.checked { return LXPalette.textSecondary }
        if value.reachable == 0 { return LXPalette.danger }
        if value.reachable < value.total { return LXPalette.warning }
        return LXPalette.success
    }

    var body: some View {
        let health = summary
        let healthLabel = healthText(health)
        let healthSymbol = healthIcon(health)
        let healthColor = healthTint(health)

        HStack(alignment: .top, spacing: 13) {
            SourceIcon(symbol: source.iconSymbol, tint: tint, size: 50)
                .opacity(isEnabled ? 1 : 0.5)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(source.name)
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

                Text(
                    source.summary.isEmpty
                        ? String(localized: "未填写描述")
                        : source.summary
                )
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                HStack(spacing: 6) {
                    CapsuleTag(
                        text: healthLabel,
                        icon: healthSymbol,
                        tint: healthColor,
                        filled: true
                    )
                    CapsuleTag(
                        text: String(localized: "\(source.mirrors.count) 条线路"),
                        icon: "network",
                        tint: LXPalette.textSecondary
                    )
                }

                if let average = health.average, isEnabled {
                    Text("平均延迟 \(average) ms · 共 \(source.qualities.map { $0.shortLabel }.joined(separator: " / "))")
                        .font(LXFont.caption(10))
                        .foregroundStyle(LXPalette.textTertiary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
        .opacity(isEnabled ? 1 : 0.64)
    }
}
