import SwiftUI
import Foundation
import UIKit

struct SourceDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var registry: SourceRegistry

    let sourceID: String

    @State private var showEdit = false
    @State private var showDeleteConfirm = false

    private var source: MusicSourceConfig? {
        registry.source(withID: sourceID)
    }

    var body: some View {
        ZStack {
            ScrollView {
                if let source {
                    content(source)
                } else {
                    missingView
                }
            }
            .scrollIndicators(.hidden)
            .background(Color.clear)
        }
        .navigationTitle(Text(source?.name ?? String(localized: "音源")))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            if let source {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            showEdit = true
                        } label: {
                            Label("编辑配置", systemImage: "square.and.pencil")
                        }
                        Button {
                            UIPasteboard.general.string = source.prettyJSON
                            Haptic.success()
                            app.showToast(
                                String(localized: "已复制「\(source.name)」的 JSON 配置"),
                                icon: "doc.on.doc"
                            )
                        } label: {
                            Label("复制 JSON", systemImage: "doc.on.doc")
                        }
                        Divider()
                        Button(role: .destructive) {
                            showDeleteConfirm = true
                        } label: {
                            Label("删除音源", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 19, weight: .semibold))
                    }
                    .accessibilityLabel("音源更多操作")
                }
            }
        }
        .sheet(isPresented: $showEdit) {
            if let source {
                AddSourceView(editingSource: source)
            }
        }
        .confirmationDialog(
            "删除音源？",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let source {
                    registry.delete(source.id)
                    app.showToast(
                        String(localized: "已删除音源「\(source.name)」"),
                        icon: "trash"
                    )
                }
                dismiss()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将同时清除该音源的线路测速数据。已保存到收藏或歌单的歌曲将无法从该音源播放。")
        }
    }

    // MARK: - Content

    private func content(_ source: MusicSourceConfig) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            headerCard(source)
            priorityCard(source)
            routingCard(source)
            mirrorsSection(source)
            endpointsSection(source)
            deleteButton(source)
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 26)
    }

    private func headerCard(_ source: MusicSourceConfig) -> some View {
        let enabled = registry.isEnabled(source.id)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                SourceIcon(symbol: source.iconSymbol, tint: Color(hex: source.tintHex), size: 64)
                    .opacity(enabled ? 1 : 0.55)

                VStack(alignment: .leading, spacing: 5) {
                    Text(source.name)
                        .font(LXFont.display(24))
                        .foregroundStyle(LXPalette.textPrimary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)

                    Text("id: \(source.id)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(LXPalette.textTertiary)
                        .lineLimit(1)

                    Text(
                        "v\(source.version) · \(source.author.isEmpty ? String(localized: "未知作者") : source.author)"
                    )
                        .font(LXFont.caption(12))
                        .foregroundStyle(LXPalette.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)
            }

            if !source.summary.isEmpty {
                Text(source.summary)
                    .font(LXFont.body(14))
                    .foregroundStyle(LXPalette.textSecondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            FlowLayout(spacing: 6, lineSpacing: 6) {
                ForEach(source.qualities) { quality in
                    CapsuleTag(text: quality.shortLabel, tint: LXPalette.textSecondary)
                }
                if !source.mirrors.isEmpty {
                    CapsuleTag(text: "\(source.mirrors.count) 条线路", icon: "network", tint: LXPalette.textSecondary)
                }
                if source.endpoints.lyric != nil {
                    CapsuleTag(text: "支持歌词", icon: "quote.bubble", tint: LXPalette.textSecondary)
                }
            }

            if let homepage = source.homepage,
               !homepage.isEmpty,
               let url = URL(string: homepage),
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                Link(destination: url) {
                    HStack(spacing: 5) {
                        Image(systemName: "globe")
                            .font(.system(size: 11, weight: .semibold))
                        Text(homepage)
                            .font(LXFont.caption(11, weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(settings.settings.accent.primary)
                }
                .buttonStyle(.plain)
            }

            Divider().overlay(LXPalette.divider)

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("启用音源")
                        .font(LXFont.body(14, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                    Text("停用后不参与搜索，保存的歌曲也不会从该音源播放。")
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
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
                .accessibilityLabel("启用音源 \(source.name)")
            }
        }
        .padding(18)
        .lxGlass(radius: 28)
    }

    private func priorityCard(_ source: MusicSourceConfig) -> some View {
        let index = registry.sources.firstIndex(where: { $0.id == source.id }) ?? 0
        let count = registry.sources.count
        return HStack(spacing: 12) {
            Image(systemName: "arrow.up.arrow.down.circle.fill")
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(settings.settings.accent.primary)

            VStack(alignment: .leading, spacing: 3) {
                Text("搜索优先级")
                    .font(LXFont.body(14, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)
                Text("越靠前，搜索结果与备用源越优先。当前 P\(index + 1) / \(count)。")
                    .font(LXFont.caption(11))
                    .foregroundStyle(LXPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                LXIconButton(systemName: "arrow.up", size: 36) {
                    registry.moveSource(id: source.id, by: -1)
                }
                .disabled(index == 0)
                .opacity(index == 0 ? 0.35 : 1)

                LXIconButton(systemName: "arrow.down", size: 36) {
                    registry.moveSource(id: source.id, by: 1)
                }
                .disabled(index >= count - 1)
                .opacity(index >= count - 1 ? 0.35 : 1)
            }
        }
        .padding(14)
        .lxGlass(radius: 22)
    }

    private func routingCard(_ source: MusicSourceConfig) -> some View {
        let summary = mirrorSummary(source)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("自动最优线路")
                        .font(LXFont.body(15, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                    Text(
                        registry.autoRoute
                            ? String(localized: "已开启。系统会优先使用实测延迟更低、近期没有失败的线路。")
                            : String(localized: "已关闭。将优先使用下方勾选的线路，失败时仍会自动回退。")
                    )
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.textSecondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Toggle("", isOn: $registry.autoRoute)
                    .labelsHidden()
                    .tint(settings.settings.accent.primary)
                    .accessibilityLabel("自动最优线路")
            }

            HStack(spacing: 10) {
                Button {
                    Task { await registry.refreshHealth(force: true, sourceID: source.id) }
                } label: {
                    HStack(spacing: 6) {
                        if registry.isTesting {
                            ProgressView()
                                .tint(LXPalette.textSecondary)
                                .scaleEffect(0.65)
                        } else {
                            Image(systemName: "waveform.path.ecg")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        Text(
                            registry.isTesting
                                ? String(localized: "测速中…")
                                : String(localized: "测试全部线路")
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
                .disabled(registry.isTesting)

                Spacer(minLength: 4)

                Text(healthOverview(summary))
                    .font(LXFont.caption(11))
                    .foregroundStyle(LXPalette.textTertiary)
                    .multilineTextAlignment(.trailing)
            }
        }
        .padding(16)
        .lxGlass(radius: 24)
    }

    private func mirrorsSection(_ source: MusicSourceConfig) -> some View {
        let mirrors = registry.routedMirrors(for: source.id)
        return VStack(alignment: .leading, spacing: 12) {
            SectionHeader(
                title: "线路",
                subtitle: registry.autoRoute
                    ? "按当前选路优先级排列，测速后实时更新"
                    : "点选右侧圆圈，指定手动优先线路"
            )

            if mirrors.isEmpty {
                Text("没有启用的线路。请编辑配置并至少启用一条 mirrors。")
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.danger)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lxGlass(radius: 20)
            } else {
                ForEach(Array(mirrors.enumerated()), id: \.element.id) { index, mirror in
                    mirrorCard(source, mirror: mirror, index: index, effectivePreferred: mirrors.first?.baseURL)
                }
            }
        }
    }

    private func mirrorCard(
        _ source: MusicSourceConfig,
        mirror: SourceMirror,
        index: Int,
        effectivePreferred: String?
    ) -> some View {
        let state = registry.health(for: source.id, mirror: mirror)
        let selected = !registry.autoRoute && effectivePreferred == mirror.baseURL
        let canUse = mirror.enabled

        return HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(mirror.name)
                        .font(LXFont.body(14, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                        .lineLimit(1)

                    if !canUse {
                        CapsuleTag(text: "已停用", icon: "pause.fill", tint: LXPalette.textTertiary)
                    } else if registry.autoRoute, index == 0 {
                        CapsuleTag(text: "当前优先", icon: "bolt.fill", tint: settings.settings.accent.primary, filled: true)
                    } else if !registry.autoRoute, index == 0 {
                        CapsuleTag(text: "优先线路", icon: "bolt.fill", tint: settings.settings.accent.primary, filled: true)
                    }
                }

                Text(mirror.baseURL)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(LXPalette.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: 8) {
                    statusTag(state)

                    if let latency = state.latencyMs {
                        Text("\(latency) ms")
                            .font(LXFont.caption(10, weight: .semibold))
                            .foregroundStyle(LXPalette.textSecondary)
                            .monospacedDigit()
                    }

                    if let checked = state.lastChecked {
                        Text(relativeTime(checked))
                            .font(LXFont.caption(10))
                            .foregroundStyle(LXPalette.textTertiary)
                    }
                }

                if let error = state.lastError {
                    Text(AppLocalization.string(error))
                        .font(LXFont.caption(10))
                        .foregroundStyle(LXPalette.danger)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 4)

            if !registry.autoRoute {
                Button {
                    guard canUse else { return }
                    Haptic.selection()
                    registry.setPreferredMirror(sourceID: source.id, baseURL: mirror.baseURL)
                } label: {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 23, weight: .semibold))
                        .foregroundStyle(selected ? settings.settings.accent.primary : LXPalette.textTertiary)
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(PressableButtonStyle(scale: 0.9))
                .disabled(!canUse)
                .opacity(canUse ? 1 : 0.4)
                .accessibilityLabel(
                    selected
                        ? String(localized: "当前优先线路 \(mirror.name)")
                        : String(localized: "设为优先线路 \(mirror.name)")
                )
            }
        }
        .padding(14)
        .background {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(LXPalette.card.opacity(0.52))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(
                    selected ? settings.settings.accent.primary.opacity(0.5) : LXPalette.stroke,
                    lineWidth: selected ? 1.2 : 0.8
                )
        }
        .opacity(canUse ? 1 : 0.6)
    }

    @ViewBuilder
    private func statusTag(_ state: MirrorHealth) -> some View {
        switch state.status {
        case .unknown:
            CapsuleTag(text: "未测速", icon: "clock", tint: LXPalette.textSecondary)
        case .reachable:
            CapsuleTag(text: "可达", icon: "checkmark.circle.fill", tint: LXPalette.success, filled: true)
        case .unreachable:
            CapsuleTag(text: "不可用", icon: "exclamationmark.triangle.fill", tint: LXPalette.danger, filled: true)
        }
    }

    private func endpointsSection(_ source: MusicSourceConfig) -> some View {
        let endpoints = source.endpoints
        return VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "接口配置", subtitle: "由音源 JSON 提供，应用不会自动修改")

            VStack(spacing: 12) {
                endpointRow(
                    label: "搜索",
                    method: endpoints.search.method ?? "GET",
                    path: endpoints.search.path,
                    extra: "itemsPath: \(endpoints.search.itemsPath.isEmpty ? String(localized: "根路径") : endpoints.search.itemsPath)"
                )

                Divider().overlay(LXPalette.divider)

                endpointRow(
                    label: "播放",
                    method: endpoints.stream.method ?? "GET",
                    path: endpoints.stream.path,
                    extra: endpoints.stream.urlPath.isEmpty
                        ? String(localized: "响应：纯文本 URL")
                        : "urlPath: \(endpoints.stream.urlPath)"
                )

                Divider().overlay(LXPalette.divider)

                if let lyric = endpoints.lyric {
                    endpointRow(
                        label: "歌词",
                        method: lyric.method ?? "GET",
                        path: lyric.path,
                        extra: lyric.lyricPath.isEmpty
                            ? String(localized: "响应：纯文本 LRC")
                            : "lyricPath: \(lyric.lyricPath)"
                    )
                    Divider().overlay(LXPalette.divider)
                } else {
                    HStack(spacing: 10) {
                        Text("歌词")
                            .font(LXFont.caption(11, weight: .semibold))
                            .foregroundStyle(LXPalette.textSecondary)
                            .frame(width: 34, alignment: .leading)
                        Text("未配置歌词接口，播放时不会请求歌词")
                            .font(LXFont.caption(11))
                            .foregroundStyle(LXPalette.textTertiary)
                    }
                    Divider().overlay(LXPalette.divider)
                }

                if let health = endpoints.health {
                    endpointRow(
                        label: "测速",
                        method: health.method ?? "GET",
                        path: health.path,
                        extra: "用于判断线路延迟与可达性"
                    )
                } else {
                    endpointRow(
                        label: "测速",
                        method: "GET",
                        path: "/",
                        extra: "未配置 health，默认请求线路根地址"
                    )
                }

                if !source.headers.isEmpty {
                    Divider().overlay(LXPalette.divider)
                    HStack(spacing: 10) {
                        Text("请求头")
                            .font(LXFont.caption(11, weight: .semibold))
                            .foregroundStyle(LXPalette.textSecondary)
                            .frame(width: 44, alignment: .leading)
                        Text("已配置 \(source.headers.count) 个通用请求头")
                            .font(LXFont.caption(11))
                            .foregroundStyle(LXPalette.textTertiary)
                    }
                }
            }
            .padding(14)
            .lxGlass(radius: 22)
        }
    }

    private func endpointRow(label: String, method: String, path: String, extra: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(AppLocalization.string(label))
                .font(LXFont.caption(11, weight: .semibold))
                .foregroundStyle(LXPalette.textSecondary)
                .frame(width: 34, alignment: .leading)

            VStack(alignment: .leading, spacing: 3) {
                Text("\(method.uppercased()) \(path)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(LXPalette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(AppLocalization.string(extra))
                    .font(LXFont.caption(10))
                    .foregroundStyle(LXPalette.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
    }

    private func deleteButton(_ source: MusicSourceConfig) -> some View {
        Button(role: .destructive) {
            Haptic.warning()
            showDeleteConfirm = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "trash")
                    .font(.system(size: 13, weight: .semibold))
                Text("删除这个音源")
                    .font(LXFont.body(14, weight: .semibold))
            }
            .foregroundStyle(LXPalette.danger)
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .background {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(LXPalette.danger.opacity(0.10))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(LXPalette.danger.opacity(0.22), lineWidth: 0.8)
            }
        }
        .buttonStyle(PressableButtonStyle(scale: 0.98))
        .accessibilityLabel("删除音源 \(source.name)")
    }

    private var missingView: some View {
        VStack(spacing: 14) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: 32, weight: .semibold))
                .foregroundStyle(LXPalette.textTertiary)
            Text("音源不存在")
                .font(LXFont.title(20))
                .foregroundStyle(LXPalette.textPrimary)
            Text("它可能已经被删除。")
                .font(LXFont.body(14))
                .foregroundStyle(LXPalette.textSecondary)
        }
        .padding(.top, 140)
    }

    // MARK: - Helpers

    private func mirrorSummary(_ source: MusicSourceConfig) -> (reachable: Int, total: Int, average: Int?, checked: Bool) {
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
        return (reachable, total, average, checked)
    }

    private func healthOverview(_ summary: (reachable: Int, total: Int, average: Int?, checked: Bool)) -> String {
        if summary.total == 0 { return String(localized: "没有启用的线路") }
        if !summary.checked { return String(localized: "尚未测速") }
        var text = String(localized: "\(summary.reachable)/\(summary.total) 条可达")
        if let average = summary.average {
            text += String(localized: " · 平均 \(average) ms")
        }
        return text
    }

    private func relativeTime(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale.current
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}
