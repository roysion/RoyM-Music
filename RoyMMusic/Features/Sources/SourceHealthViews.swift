import SwiftUI

/// Process-wide guard so the automatic health check on the Sources screen only
/// runs once per session, even if the view is recreated.
@MainActor
enum SourceHealthAutoCheckSession {
    static var didAutoRunAll = false
}

// MARK: - Status presentation

extension SourceHealthStatus {
    /// Short label used by badges and result rows.
    var displayTitle: String {
        switch self {
        case .healthy:
            return String(localized: "健康")
        case .unhealthy:
            return String(localized: "不可用")
        case .transientFailure:
            return String(localized: "暂时失败")
        case .unsupported:
            return String(localized: "不支持检测")
        case .cancelled:
            return String(localized: "已取消")
        }
    }

    var displaySymbol: String {
        switch self {
        case .healthy:
            return "checkmark.circle.fill"
        case .unhealthy:
            return "xmark.octagon.fill"
        case .transientFailure:
            return "exclamationmark.triangle.fill"
        case .unsupported:
            return "questionmark.circle.fill"
        case .cancelled:
            return "minus.circle.fill"
        }
    }

    var displayTint: Color {
        switch self {
        case .healthy:
            return LXPalette.success
        case .unhealthy:
            return LXPalette.danger
        case .transientFailure:
            return LXPalette.warning
        case .unsupported:
            return LXPalette.textSecondary
        case .cancelled:
            return LXPalette.textTertiary
        }
    }
}

/// Compact health state badge embedded in source cards.
struct SourceHealthBadge: View {
    let result: SourceHealthResult

    var body: some View {
        HStack(spacing: 5) {
            CapsuleTag(
                text: result.status.displayTitle,
                icon: result.status.displaySymbol,
                tint: result.status.displayTint,
                filled: true
            )
            if result.autoDisabled {
                CapsuleTag(
                    text: String(localized: "已自动停用"),
                    icon: "pause.circle.fill",
                    tint: LXPalette.danger
                )
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        var text = String(localized: "检测结果：\(result.status.displayTitle)")
        if result.autoDisabled {
            text += String(localized: "，已自动停用")
        }
        return text
    }
}

// MARK: - Selection helpers

/// Round selection affordance shown at the leading edge of a card in edit mode.
struct SourceSelectionIndicator: View {
    let isSelected: Bool
    var tint: Color = LXPalette.textPrimary

    var body: some View {
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 21, weight: .semibold))
            .foregroundStyle(isSelected ? tint : LXPalette.textTertiary)
            .accessibilityLabel(
                isSelected
                    ? String(localized: "已选择")
                    : String(localized: "未选择")
            )
    }
}

/// "Select all" row shown above a source list while batch selection is active.
struct SourceSelectionControlRow: View {
    let allSelected: Bool
    let selectedCount: Int
    let onToggleAll: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onToggleAll) {
                HStack(spacing: 5) {
                    Image(systemName: allSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 11, weight: .bold))
                    Text(
                        allSelected
                            ? String(localized: "取消全选")
                            : String(localized: "全选")
                    )
                    .font(LXFont.caption(12, weight: .semibold))
                }
                .foregroundStyle(LXPalette.textPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Capsule().fill(LXPalette.card.opacity(0.72)))
                .overlay(
                    Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
                )
            }
            .buttonStyle(PressableButtonStyle(scale: 0.96))
            .accessibilityLabel(
                allSelected
                    ? String(localized: "取消全选音源")
                    : String(localized: "全选音源")
            )

            Spacer(minLength: 4)

            Text(String(localized: "已选择 \(selectedCount) 个"))
                .font(LXFont.caption(11, weight: .semibold))
                .foregroundStyle(LXPalette.textSecondary)
                .monospacedDigit()
        }
        .padding(.horizontal, 2)
    }
}

/// Floating bottom bar with cancel/delete actions for batch selection.
struct SourceBatchDeleteBar: View {
    let selectedCount: Int
    let deleteTitle: String
    let deleteAccessibilityLabel: String
    let onCancel: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onCancel) {
                Text("取消")
                    .font(LXFont.body(14, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)
                    .padding(.horizontal, 18)
                    .frame(height: 46)
                    .background(Capsule().fill(LXPalette.card.opacity(0.82)))
                    .overlay(
                        Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
                    )
            }
            .buttonStyle(PressableButtonStyle(scale: 0.96))
            .accessibilityLabel(String(localized: "取消选择"))

            Button(action: onDelete) {
                HStack(spacing: 7) {
                    Image(systemName: "trash")
                        .font(.system(size: 12, weight: .bold))
                    Text(deleteTitle)
                        .font(LXFont.body(14, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(
                    Capsule().fill(
                        LinearGradient(
                            colors: [LXPalette.danger, LXPalette.danger.opacity(0.74)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                )
                .overlay(
                    Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
                )
                .opacity(selectedCount == 0 ? 0.45 : 1)
            }
            .buttonStyle(PressableButtonStyle(scale: 0.98))
            .disabled(selectedCount == 0)
            .accessibilityLabel(deleteAccessibilityLabel)
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background {
            LinearGradient(
                colors: [LXPalette.background.opacity(0), LXPalette.background.opacity(0.92)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
        }
    }
}

// MARK: - Import progress

/// Non-blocking progress row for import screens while newly imported sources
/// are being probed.
struct SourceHealthImportProgress: View {
    @EnvironmentObject private var sourceHealth: SourceHealthCenter

    var body: some View {
        if sourceHealth.isChecking {
            HStack(spacing: 7) {
                ProgressView()
                    .tint(LXPalette.textSecondary)
                    .scaleEffect(0.65)

                Text(
                    sourceHealth.progress.total > 0
                        ? String(
                            localized: "正在检测音源可用性 \(sourceHealth.progress.done)/\(sourceHealth.progress.total)"
                        )
                        : String(localized: "正在检测音源可用性…")
                )
                .font(LXFont.caption(11, weight: .semibold))
                .foregroundStyle(LXPalette.textSecondary)

                Spacer(minLength: 4)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Capsule().fill(LXPalette.card.opacity(0.72)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8))
            .accessibilityElement(children: .combine)
        }
    }
}

// MARK: - Health results sheet

struct SourceHealthSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var sourceHealth: SourceHealthCenter
    @State private var probeQueryDraft = ""

    /// Failed sources are shown first so the actionable results are on top.
    private let statusOrder: [SourceHealthStatus] = [
        .unhealthy,
        .transientFailure,
        .unsupported,
        .cancelled,
        .healthy
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        statusCard
                        probeKeywordsCard
                        autoDisableCard
                        resultsContent
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 26)
                }
                .scrollIndicators(.hidden)
            }
            .navigationTitle("音源检测")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                    .font(LXFont.body(14, weight: .medium))
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .onAppear {
            probeQueryDraft = sourceHealth.probeQuery
        }
        .onChange(of: sourceHealth.probeQuery) { _, newValue in
            probeQueryDraft = newValue
        }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                SourceIcon(
                    symbol: "waveform.path.ecg",
                    tint: settings.settings.accent.primary,
                    size: 42
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        sourceHealth.isChecking
                            ? String(localized: "正在检测音源…")
                            : String(localized: "检测结果")
                    )
                    .font(LXFont.body(15, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)

                    Text(statusSubtitle)
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)
            }

            if sourceHealth.isChecking {
                ProgressView(
                    value: sourceHealth.progress.total > 0
                        ? sourceHealth.progress.fraction
                        : 0
                )
                .tint(settings.settings.accent.primary)

                HStack(spacing: 10) {
                    Text(
                        String(
                            localized: "已完成 \(sourceHealth.progress.done)/\(sourceHealth.progress.total)"
                        )
                    )
                    .font(LXFont.caption(11, weight: .semibold))
                    .foregroundStyle(LXPalette.textSecondary)
                    .monospacedDigit()

                    Spacer(minLength: 4)

                    Button {
                        sourceHealth.cancel()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "stop.circle")
                                .font(.system(size: 11, weight: .semibold))
                            Text("取消检测")
                                .font(LXFont.caption(12, weight: .semibold))
                        }
                        .foregroundStyle(LXPalette.textPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(LXPalette.card.opacity(0.72)))
                        .overlay(
                            Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
                        )
                    }
                    .buttonStyle(PressableButtonStyle(scale: 0.96))
                    .accessibilityLabel(String(localized: "取消检测音源"))
                }
            } else {
                HStack(spacing: 10) {
                    Button {
                        Haptic.light()
                        sourceHealth.startCheckAll()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11, weight: .semibold))
                            Text(
                                sourceHealth.visibleResults.isEmpty
                                    ? String(localized: "检测全部音源")
                                    : String(localized: "重新检测全部")
                            )
                            .font(LXFont.caption(12, weight: .semibold))
                        }
                        .foregroundStyle(LXPalette.textPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(LXPalette.card.opacity(0.72)))
                        .overlay(
                            Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
                        )
                    }
                    .buttonStyle(PressableButtonStyle(scale: 0.96))
                    .accessibilityLabel(String(localized: "检测全部已启用音源"))

                    Text(resultSummaryText)
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.textTertiary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !sourceHealth.visibleResults.isEmpty {
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(statusOrder, id: \.rawValue) { status in
                        let count = sourceHealth.visibleResults.filter { $0.status == status }.count
                        if count > 0 {
                            CapsuleTag(
                                text: String(localized: "\(status.displayTitle) \(count)"),
                                icon: status.displaySymbol,
                                tint: status.displayTint
                            )
                        }
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(resultSummaryText)
            }
        }
        .padding(16)
        .lxGlass(radius: 24)
    }

    private var statusSubtitle: String {
        if sourceHealth.isChecking {
            if !sourceHealth.visibleResults.isEmpty {
                return String(localized: "正在刷新上次检测结果；新结果会逐项替换，网络异常或超时不会自动停用音源。")
            }
            return String(localized: "仅检测已启用的音源，网络异常或超时不会自动停用音源。")
        }
        if sourceHealth.visibleResults.isEmpty {
            return String(localized: "检查已启用的 JSON / 洛雪 JS / MusicFree 音源能否正常搜索和解析。")
        }
        if let lastChecked = sourceHealth.lastCheckedAt {
            return String(
                localized: "以下为最近一次检测保存的结果（最近检测于 \(lastChecked.formatted(date: .abbreviated, time: .shortened))）。重新检测可刷新。"
            )
        }
        return String(localized: "可对任意音源重新检测，或重新检测全部已启用音源。")
    }

    /// Counts of the currently visible results. When results are empty this
    /// falls back to a hint instead of "0".
    private var resultSummaryText: String {
        let results = sourceHealth.visibleResults
        guard !results.isEmpty else {
            return String(localized: "尚无检测结果")
        }
        let healthy = results.filter { $0.status == .healthy }.count
        let unhealthy = results.filter { $0.status == .unhealthy }.count
        let transient = results.filter { $0.status == .transientFailure }.count
        let unsupported = results.filter { $0.status == .unsupported }.count
        return String(
            localized: "健康 \(healthy) · 不可用 \(unhealthy) · 暂时失败 \(transient) · 不支持检测 \(unsupported)"
        )
    }

    private var autoDisableCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $sourceHealth.autoDisableFailures) {
                Text("自动停用不可用音源")
                    .font(LXFont.body(14, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)
            }
            .tint(settings.settings.accent.primary)
            .accessibilityLabel(String(localized: "自动停用不可用音源"))

            Text("只有确认不可用的音源才会被自动停用；网络异常、超时、取消检测或插件不支持搜索都不会自动停用。")
                .font(LXFont.caption(11))
                .foregroundStyle(LXPalette.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(2)
        }
        .padding(16)
        .lxGlass(radius: 24)
    }

    private var probeKeywordsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("检测关键词")
                    .font(LXFont.body(14, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)

                Spacer(minLength: 4)

                Text("\(SourceHealthCenter.parseProbeQueries(from: probeQueryDraft).count)/\(SourceHealthCenter.maxProbeQueries)")
                    .font(LXFont.caption(11, weight: .semibold))
                    .foregroundStyle(LXPalette.textTertiary)
                    .monospacedDigit()
            }

            TextField("例如：晴天，周杰伦", text: $probeQueryDraft, axis: .vertical)
                .font(LXFont.body(14))
                .foregroundStyle(LXPalette.textPrimary)
                .lineLimit(2...4)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit { saveProbeQuery() }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(LXPalette.card.opacity(0.56))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(LXPalette.stroke, lineWidth: 0.8)
                }
                .accessibilityLabel(String(localized: "检测关键词"))

            Text(
                String(
                    localized: "用逗号、中文逗号、顿号、分号或换行分隔；按顺序逐个测试，任一关键词成功即视为健康。最多 \(SourceHealthCenter.maxProbeQueries) 个，留空使用默认关键词：\(SourceHealthCenter.defaultProbeQueries.joined(separator: "、"))。"
                )
            )
            .font(LXFont.caption(11))
            .foregroundStyle(LXPalette.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
            .lineSpacing(2)

            HStack(spacing: 8) {
                Text("关键词会自动去重，超出上限的部分会被忽略。")
                    .font(LXFont.caption(10))
                    .foregroundStyle(LXPalette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 4)

                Button {
                    Haptic.light()
                    saveProbeQuery()
                } label: {
                    Text("保存关键词")
                        .font(LXFont.caption(12, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(LXPalette.card.opacity(0.72)))
                        .overlay(
                            Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
                        )
                }
                .buttonStyle(PressableButtonStyle(scale: 0.96))
                .disabled(!hasUnsavedProbeQuery)
                .opacity(hasUnsavedProbeQuery ? 1 : 0.45)
                .accessibilityLabel(String(localized: "保存检测关键词"))
            }
        }
        .padding(16)
        .lxGlass(radius: 24)
    }

    private var hasUnsavedProbeQuery: Bool {
        SourceHealthCenter.normalizedProbeQueryText(probeQueryDraft) != sourceHealth.probeQuery
    }

    private func saveProbeQuery() {
        sourceHealth.updateProbeQuery(probeQueryDraft)
        probeQueryDraft = sourceHealth.probeQuery
    }

    @ViewBuilder
    private var resultsContent: some View {
        if sourceHealth.visibleResults.isEmpty {
            EmptyStateView(
                icon: "waveform.path.ecg",
                title: "还没有检测结果",
                message: "检测会使用真实搜索与播放地址解析来验证每个已启用的音源。",
                actionTitle: "检测全部音源",
                action: {
                    Haptic.light()
                    sourceHealth.startCheckAll()
                }
            )
        } else {
            ForEach(statusOrder, id: \.rawValue) { status in
                let results = sourceHealth.visibleResults.filter { $0.status == status }
                if !results.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: status.displaySymbol)
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(status.displayTint)
                            Text(status.displayTitle)
                                .font(LXFont.caption(12, weight: .semibold))
                                .foregroundStyle(LXPalette.textSecondary)
                            Text("\(results.count)")
                                .font(LXFont.caption(11, weight: .semibold))
                                .foregroundStyle(LXPalette.textTertiary)
                                .monospacedDigit()
                        }
                        .padding(.horizontal, 2)

                        ForEach(results) { result in
                            SourceHealthResultRow(result: result)
                        }
                    }
                }
            }
        }
    }
}

private struct SourceHealthResultRow: View {
    @EnvironmentObject private var sourceHealth: SourceHealthCenter
    @State private var didReenable = false

    let result: SourceHealthResult

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: result.status.displaySymbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(result.status.displayTint)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    Text(result.name)
                        .font(LXFont.caption(12, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(result.kind.title)
                        .font(LXFont.caption(10))
                        .foregroundStyle(LXPalette.textTertiary)
                }

                Spacer(minLength: 4)

                CapsuleTag(
                    text: result.status.displayTitle,
                    icon: result.status.displaySymbol,
                    tint: result.status.displayTint,
                    filled: true
                )
            }

            if let message = result.errorMessage, !message.isEmpty {
                Text(AppLocalization.string(message))
                    .font(LXFont.caption(11))
                    .foregroundStyle(
                        result.status == .unhealthy
                            ? LXPalette.danger
                            : LXPalette.warning
                    )
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                if result.autoDisabled {
                    CapsuleTag(
                        text: String(localized: "已自动停用"),
                        icon: "pause.circle.fill",
                        tint: LXPalette.danger
                    )
                }

                if result.autoDisabled, !didReenable {
                    Button {
                        Haptic.light()
                        sourceHealth.setSourceEnabled(
                            true,
                            kind: result.kind,
                            sourceID: result.sourceID
                        )
                        didReenable = true
                    } label: {
                        Text("重新启用")
                            .font(LXFont.caption(11, weight: .semibold))
                            .foregroundStyle(LXPalette.textPrimary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(LXPalette.card.opacity(0.72)))
                            .overlay(
                                Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
                            )
                    }
                    .buttonStyle(PressableButtonStyle(scale: 0.96))
                    .accessibilityLabel(
                        String(localized: "重新启用音源 \(result.name)")
                    )
                }

                Spacer(minLength: 4)

                Button {
                    Haptic.light()
                    sourceHealth.startCheckSource(
                        kind: result.kind,
                        sourceID: result.sourceID
                    )
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 9, weight: .bold))
                        Text("重新检测")
                            .font(LXFont.caption(11, weight: .semibold))
                    }
                    .foregroundStyle(LXPalette.textSecondary)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
                .disabled(sourceHealth.isChecking)
                .opacity(sourceHealth.isChecking ? 0.45 : 1)
                .accessibilityLabel(String(localized: "重新检测 \(result.name)"))
            }

            Text(
                String(
                    localized: "检测于 \(result.checkedAt.formatted(date: .abbreviated, time: .shortened))"
                )
            )
            .font(LXFont.caption(10))
            .foregroundStyle(LXPalette.textTertiary)
        }
        .padding(12)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(LXPalette.card.opacity(0.72))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(LXPalette.stroke, lineWidth: 0.7)
        }
        .accessibilityElement(children: .contain)
    }
}
