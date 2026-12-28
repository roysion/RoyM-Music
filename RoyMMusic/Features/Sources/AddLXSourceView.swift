import SwiftUI
import Foundation
import UIKit
import UniformTypeIdentifiers

struct AddLXSourceView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var lxSources: LXSourceManager
    @EnvironmentObject private var sourceHealth: SourceHealthCenter

    @State private var mode: ImportMode = .url
    @State private var remoteURL = ""
    @State private var scriptText = ""
    @State private var importedFileName: String?
    @State private var validationError: String?
    @State private var isImporting = false
    @State private var showFileImporter = false
    @State private var pendingPreview: LXScriptImportPreview?
    @State private var batchEntries: [BatchFilePreview] = []
    @State private var batchResultRows: [BatchImportRow] = []
    @State private var batchProgressText: String?

    enum ImportMode: String, CaseIterable, Identifiable {
        case url
        case paste
        case file

        var id: String { rawValue }

        var title: String {
            switch self {
            case .url: return String(localized: "从链接导入")
            case .paste: return String(localized: "粘贴脚本")
            case .file: return String(localized: "从文件导入")
            }
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        intro

                        PillSegmentedControl(
                            options: ImportMode.allCases,
                            selection: $mode,
                            title: { $0.title }
                        )
                        .disabled(isImporting)

                        modeContent

                        if let pendingPreview {
                            importPreviewCard(pendingPreview)
                        }

                        if let validationError {
                            errorBanner(validationError)
                        }

                        Text("脚本会保存在这台设备上，并在本地 JavaScriptCore 中运行。应用使用内置平台搜索提供歌曲信息，脚本负责解析播放地址。请只导入可信来源的脚本。")
                            .font(LXFont.caption(11))
                            .foregroundStyle(LXPalette.textTertiary)
                            .lineSpacing(3)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.horizontal, 8)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 26)
                }
                .scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle("导入 JS 音源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") {
                        dismiss()
                    }
                    .font(LXFont.body(14, weight: .medium))
                    .disabled(isImporting)
                }
            }
            .onChange(of: mode) { _, _ in
                validationError = nil
                pendingPreview = nil
                batchEntries = []
                batchResultRows = []
                batchProgressText = nil
            }
            .onChange(of: scriptText) { _, _ in
                pendingPreview = nil
            }
            .onChange(of: remoteURL) { _, _ in
                pendingPreview = nil
            }
            .fileImporter(
                isPresented: $showFileImporter,
                // Use the broad data type: some Files providers report .js
                // scripts with a private/dynamic UTI that does not conform to
                // public.plain-text or public.source-code, which left the
                // document picker's files greyed out and the confirm button
                // disabled. We validate UTF-8 and size after selection.
                allowedContentTypes: [.data],
                allowsMultipleSelection: true
            ) { result in
                handleFileSelection(result)
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(isImporting)
    }

    // MARK: - Intro

    private var intro: some View {
        HStack(alignment: .top, spacing: 12) {
            SourceIcon(symbol: "curlybraces", tint: LXPalette.warning, size: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text("导入洛雪 JS 自定义源")
                    .font(LXFont.body(16, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)
                Text("兼容洛雪音乐自定义源协议，目前使用脚本的 musicUrl 动作解析播放地址。预览时会初始化脚本并检查支持的平台，确认后才会导入。MusicFree 插件请使用「MusicFree 音源」入口。")
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(2)
            }
        }
        .padding(16)
        .lxGlass(radius: 24)
    }

    // MARK: - Mode contents

    @ViewBuilder
    private var modeContent: some View {
        switch mode {
        case .url:
            urlImportContent
        case .paste:
            pasteImportContent
        case .file:
            fileImportContent
        }
    }

    private var urlImportContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("填写返回 JavaScript 自定义源的 http/https 地址。支持 GitHub Raw 及可访问它的加速地址。")
                .font(LXFont.caption(12))
                .foregroundStyle(LXPalette.textSecondary)
                .lineSpacing(3)

            HStack(spacing: 10) {
                Image(systemName: "link")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(LXPalette.textTertiary)

                TextField("https://example.com/lx-source.js", text: $remoteURL)
                    .font(LXFont.body(14))
                    .foregroundStyle(LXPalette.textPrimary)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .onSubmit { previewFromURL() }
                    .disabled(isImporting)

                Button {
                    pasteRemoteURL()
                } label: {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(LXPalette.textSecondary)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(LXPalette.card.opacity(0.72)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("粘贴链接")
                .disabled(isImporting)
            }
            .padding(.horizontal, 14)
            .frame(height: 52)
            .background {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(LXPalette.card.opacity(0.56))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(LXPalette.stroke, lineWidth: 0.8)
            }

            if isImporting {
                importingBanner(text: "正在下载并检查脚本…")
            } else {
                PrimaryButton(title: "下载并预览", icon: "arrow.down.circle", expand: true) {
                    previewFromURL()
                }
                .disabled(remoteURL.lxTrimmed.isEmpty)
                .opacity(remoteURL.lxTrimmed.isEmpty ? 0.45 : 1)
                .accessibilityLabel("下载并预览 JS 音源")
            }

            Text("预览时会校验脚本元数据与平台声明并显示详情，确认后才会导入；JSON 音源请使用「添加 JSON 音源」，MusicFree 插件请使用「MusicFree 音源」。")
                .font(LXFont.caption(11))
                .foregroundStyle(LXPalette.textTertiary)
                .lineSpacing(2)
        }
        .padding(16)
        .lxGlass(radius: 24)
    }

    private var pasteImportContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                smallAction("粘贴剪贴板", icon: "doc.on.clipboard") {
                    pasteFromClipboard()
                }

                if !scriptText.lxTrimmed.isEmpty {
                    smallAction("清空", icon: "xmark") {
                        scriptText = ""
                        importedFileName = nil
                        validationError = nil
                    }
                }

                Spacer(minLength: 0)
            }

            if let importedFileName {
                HStack(spacing: 6) {
                    Image(systemName: "doc.text")
                        .font(.system(size: 11, weight: .semibold))
                    Text("已读取文件：\(importedFileName)")
                        .font(LXFont.caption(11, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(LXPalette.textSecondary)
            }

            ZStack(alignment: .topLeading) {
                if scriptText.lxTrimmed.isEmpty {
                    Text("在这里粘贴洛雪 JS 自定义源脚本内容…")
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(LXPalette.textTertiary)
                        .padding(.top, 15)
                        .padding(.leading, 14)
                        .allowsHitTesting(false)
                }

                TextEditor(text: $scriptText)
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(LXPalette.textPrimary)
                    .scrollContentBackground(.hidden)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .padding(8)
                    .frame(height: 330)
                    .disabled(isImporting)
            }
            .background {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(LXPalette.card.opacity(0.56))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(LXPalette.stroke, lineWidth: 0.8)
            }

            if isImporting {
                importingBanner(text: "正在校验并初始化脚本…")
            } else {
                PrimaryButton(title: "预览脚本", icon: "magnifyingglass", expand: true) {
                    previewFromPaste()
                }
                .disabled(scriptText.lxTrimmed.isEmpty)
                .opacity(scriptText.lxTrimmed.isEmpty ? 0.45 : 1)
                .accessibilityLabel("预览 JS 音源脚本")
            }
        }
    }

    @ViewBuilder
    private var fileImportContent: some View {
        if isImporting {
            VStack(spacing: 12) {
                importingBanner(text: batchProgressText ?? "正在检查或导入脚本…")
                Text("请保持此页面打开，完成或失败的文件都会在结果中列出。")
                    .font(LXFont.caption(11))
                    .foregroundStyle(LXPalette.textTertiary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if !batchEntries.isEmpty {
            batchPreviewSection
        } else if !batchResultRows.isEmpty {
            batchSummarySection
        } else {
            filePickerContent
        }
    }

    private var filePickerContent: some View {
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

                    Text("选择 JS 脚本文件")
                        .font(LXFont.body(15, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)

                    Text("从「文件」App 选择 .js、.txt 或其他纯文本脚本。选择单个文件会切换到「粘贴脚本」模式供检查；选择多个文件会逐个预览并批量导入。")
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
            .disabled(isImporting)
            .accessibilityLabel("选择 JS 脚本文件，可多选")
            .accessibilityHint("选择一个文件会进入粘贴模式检查；选择多个文件会逐个预览并批量导入。")

            Text("也可以复制脚本内容后，使用「粘贴脚本」模式。")
                .font(LXFont.caption(11))
                .foregroundStyle(LXPalette.textTertiary)
                .multilineTextAlignment(.center)
        }
    }

    // MARK: - Import preview

    private func importPreviewCard(_ preview: LXScriptImportPreview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(LXPalette.warning)
                Text("导入预览")
                    .font(LXFont.body(15, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)
                Spacer(minLength: 4)
                Text("确认后才会启用")
                    .font(LXFont.caption(10))
                    .foregroundStyle(LXPalette.textTertiary)
            }

            previewDetails(preview)

            HStack(spacing: 10) {
                smallAction("取消", icon: "xmark") {
                    pendingPreview = nil
                    validationError = nil
                }
                .accessibilityLabel("取消导入预览")

                PrimaryButton(title: "确认导入并启用", icon: "checkmark.circle", expand: true) {
                    confirmPreview(preview)
                }
                .disabled(isImporting)
                .opacity(isImporting ? 0.45 : 1)
                .accessibilityLabel("确认导入并启用 JS 音源 \(preview.metadata.name)")
            }
        }
        .padding(16)
        .lxGlass(radius: 24)
    }

    @ViewBuilder
    private func previewDetails(_ preview: LXScriptImportPreview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(preview.metadata.name)
                .font(LXFont.body(17, weight: .semibold))
                .foregroundStyle(LXPalette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            Text(
                "v\(preview.metadata.version) · \(preview.metadata.author.isEmpty ? String(localized: "未知作者") : preview.metadata.author)"
            )
                .font(LXFont.caption(12, weight: .semibold))
                .foregroundStyle(LXPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if !preview.metadata.description.isEmpty {
                Text(preview.metadata.description)
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            FlowLayout(spacing: 6, lineSpacing: 6) {
                CapsuleTag(
                    text: String(localized: "脚本大小 \(preview.scriptSizeLabel)"),
                    icon: "internaldrive",
                    tint: LXPalette.textSecondary
                )
                CapsuleTag(
                    text: String(localized: "\(preview.platforms.count) 个可用平台"),
                    icon: "square.stack.3d.up",
                    tint: preview.platforms.isEmpty ? LXPalette.warning : LXPalette.textSecondary
                )
            }

            Text("支持平台")
                .font(LXFont.caption(10, weight: .semibold))
                .foregroundStyle(LXPalette.textTertiary)

            if preview.platforms.isEmpty {
                Text("未声明可用平台")
                    .font(LXFont.caption(11, weight: .semibold))
                    .foregroundStyle(LXPalette.warning)
            } else {
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(preview.platforms) { support in
                        CapsuleTag(
                            text: "\(support.platform.shortTitle) \(support.qualityLabel)",
                            icon: support.platform.symbolName,
                            tint: LXPalette.textSecondary
                        )
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("支持平台：\(preview.platformSummary)")
            }

            if !preview.sourceLabel.isEmpty {
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "link")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.top, 1)
                    Text("来源：\(preview.sourceLabel)")
                        .font(LXFont.caption(10))
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(LXPalette.textTertiary)
            }

            if !preview.warnings.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(preview.warnings.enumerated()), id: \.offset) { _, warning in
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .padding(.top, 1)
                            Text(AppLocalization.string(warning))
                                .font(LXFont.caption(11))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .foregroundStyle(LXPalette.warning)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("注意事项：\(preview.warnings.joined(separator: "；"))")
            }
        }
    }

    // MARK: - Batch import

    private var batchPreviewSection: some View {
        let importableCount = batchEntries.filter { $0.preview != nil }.count
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "checklist")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(LXPalette.warning)
                Text("批量导入预览")
                    .font(LXFont.body(15, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)
                Spacer(minLength: 4)
                Text("共 \(batchEntries.count) 个文件")
                    .font(LXFont.caption(10))
                    .foregroundStyle(LXPalette.textTertiary)
            }

            Text("已检查 \(batchEntries.count) 个文件，其中 \(importableCount) 个通过检查。确认后会逐个重新校验并导入；有问题的文件不会影响其他文件。")
                .font(LXFont.caption(11))
                .foregroundStyle(LXPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(2)

            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(batchEntries) { entry in
                    batchEntryCard(entry)
                }
            }

            HStack(spacing: 10) {
                smallAction("取消", icon: "xmark") {
                    resetBatchPreview()
                }
                .accessibilityLabel("取消批量导入预览")

                PrimaryButton(
                    title: String(localized: "确认导入 \(importableCount) 个"),
                    icon: "checkmark.circle",
                    expand: true
                ) {
                    confirmBatchImport()
                }
                .disabled(importableCount == 0)
                .opacity(importableCount == 0 ? 0.45 : 1)
                .accessibilityLabel("确认导入 \(importableCount) 个 JS 音源")
            }
        }
        .padding(16)
        // A batch can contain many preview cards; use a flat surface instead
        // of a live material so scrolling stays smooth.
        .lxCard(radius: 24, color: LXPalette.card.opacity(0.94), shadow: false)
    }

    private func batchEntryCard(_ entry: BatchFilePreview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: entry.preview == nil ? "exclamationmark.triangle.fill" : "doc.text")
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.top, 1)
                    .foregroundStyle(entry.preview == nil ? LXPalette.danger : LXPalette.textSecondary)
                Text(entry.fileName)
                    .font(LXFont.caption(12, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                CapsuleTag(
                    text: entry.preview == nil
                        ? String(localized: "不可导入")
                        : String(localized: "可导入"),
                    icon: entry.preview == nil ? "xmark.circle.fill" : "checkmark.circle.fill",
                    tint: entry.preview == nil ? LXPalette.danger : LXPalette.success
                )
            }

            if let preview = entry.preview {
                previewDetails(preview)
            } else {
                Text(AppLocalization.string(entry.errorMessage ?? "检查失败"))
                    .font(LXFont.caption(11))
                    .foregroundStyle(LXPalette.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .background {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(LXPalette.card.opacity(0.45))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(LXPalette.stroke, lineWidth: 0.7)
        }
    }

    private var batchSummarySection: some View {
        let successCount = batchResultRows.filter { $0.succeeded }.count
        let failureCount = batchResultRows.count - successCount
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "checklist")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(LXPalette.warning)
                Text("批量导入结果")
                    .font(LXFont.body(15, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)
                Spacer(minLength: 4)
            }

            Text("成功 \(successCount) 个 · 失败 \(failureCount) 个")
                .font(LXFont.caption(12, weight: .semibold))
                .foregroundStyle(failureCount == 0 ? LXPalette.success : LXPalette.warning)
                .fixedSize(horizontal: false, vertical: true)

            SourceHealthImportProgress()

            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(batchResultRows) { row in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: row.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.top, 1)
                            .foregroundStyle(row.succeeded ? LXPalette.success : LXPalette.danger)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.label)
                                .font(LXFont.caption(12, weight: .semibold))
                                .foregroundStyle(LXPalette.textPrimary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(AppLocalization.string(row.detail))
                                .font(LXFont.caption(11))
                                .foregroundStyle(LXPalette.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(
                        "\(row.label)：\(row.succeeded ? String(localized: "成功") : String(localized: "失败"))，\(row.detail)"
                    )
                }
            }

            PrimaryButton(title: "完成", icon: "checkmark", expand: true) {
                finishBatchSummary()
            }
            .accessibilityLabel("完成批量导入")
        }
        .padding(16)
        .lxCard(radius: 24, color: LXPalette.card.opacity(0.94), shadow: false)
    }

    // MARK: - Shared controls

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
        .disabled(isImporting)
    }

    private func importingBanner(text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                .tint(.white)
            Text(AppLocalization.string(text))
                .font(LXFont.body(15, weight: .semibold))
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
        .frame(height: 50)
        .background(Capsule().fill(settings.settings.accent.gradient))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(LXPalette.warning)
                .padding(.top, 1)
            Text(AppLocalization.string(message))
                .font(LXFont.caption(12))
                .foregroundStyle(LXPalette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(2)
            Spacer(minLength: 0)
        }
        .padding(14)
        .background {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(LXPalette.warning.opacity(0.10))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(LXPalette.warning.opacity(0.24), lineWidth: 0.8)
        }
    }

    // MARK: - Actions

    private func pasteRemoteURL() {
        guard let text = UIPasteboard.general.string, !text.isBlank else {
            validationError = String(localized: "剪贴板里没有可用的链接。")
            return
        }
        remoteURL = text.trimmingCharacters(in: .whitespacesAndNewlines)
        validationError = nil
        Haptic.light()
    }

    private func pasteFromClipboard() {
        guard let text = UIPasteboard.general.string, !text.isBlank else {
            validationError = String(localized: "剪贴板里没有可用的脚本内容。")
            return
        }
        scriptText = text
        importedFileName = nil
        validationError = MusicFreeContentDetector.isPlugin(text)
            ? MusicFreeContentGuidance.notLXSource
            : nil
        Haptic.light()
    }

    private func previewFromURL() {
        guard !isImporting else { return }
        let trimmed = remoteURL.lxTrimmed
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            validationError = String(localized: "请输入有效的 http 或 https 链接。")
            return
        }
        Haptic.light()
        isImporting = true
        validationError = nil
        pendingPreview = nil
        Task { @MainActor in
            defer { isImporting = false }
            do {
                let text = try await downloadRemoteScript(url)
                if MusicFreeContentDetector.isPlugin(text) {
                    validationError = MusicFreeContentGuidance.notLXSource
                    pendingPreview = nil
                    return
                }
                let label = url.lastPathComponent.isEmpty
                    ? (url.host ?? url.absoluteString)
                    : url.lastPathComponent
                let preview = try await lxSources.previewScript(
                    text: text,
                    sourceLabel: label,
                    sourceURL: url.absoluteString
                )
                pendingPreview = preview
                Haptic.light()
            } catch {
                validationError = error.localizedDescription
            }
        }
    }

    private func previewFromPaste() {
        guard !isImporting else { return }
        let text = scriptText
        guard !text.lxTrimmed.isEmpty else {
            validationError = String(localized: "请先粘贴脚本内容。")
            return
        }
        if MusicFreeContentDetector.isPlugin(text) {
            pendingPreview = nil
            validationError = MusicFreeContentGuidance.notLXSource
            return
        }
        Haptic.light()
        isImporting = true
        validationError = nil
        pendingPreview = nil
        Task { @MainActor in
            defer { isImporting = false }
            do {
                let preview = try await lxSources.previewScript(
                    text: text,
                    sourceLabel: importedFileName ?? String(localized: "粘贴的脚本"),
                    sourceURL: nil,
                    fileName: importedFileName
                )
                pendingPreview = preview
                Haptic.light()
            } catch {
                validationError = error.localizedDescription
            }
        }
    }

    private func confirmPreview(_ preview: LXScriptImportPreview) {
        guard !isImporting else { return }
        Haptic.light()
        isImporting = true
        validationError = nil
        Task { @MainActor in
            defer { isImporting = false }
            do {
                // Re-validate and initialize at confirmation time. A preview
                // alone never writes the source or enables it.
                let record = try await lxSources.importScript(
                    text: preview.rawScript,
                    sourceURL: preview.sourceURL
                )
                Haptic.success()
                app.showToast(
                    String(localized: "已导入 JS 音源「\(record.metadata.name)」"),
                    icon: "curlybraces"
                )
                sourceHealth.startCheckSource(
                    kind: .lx,
                    sourceID: record.id.uuidString
                )
                dismiss()
            } catch {
                pendingPreview = nil
                validationError = error.localizedDescription
            }
        }
    }

    private func readScriptFile(_ url: URL) throws -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let fileSize = values.fileSize,
           fileSize > LXSourceManager.maxScriptBytes {
            throw LXImportError.tooLarge
        }
        let data = try Data(contentsOf: url)
        guard data.count <= LXSourceManager.maxScriptBytes else {
            throw LXImportError.tooLarge
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw LXImportError.invalidText
        }
        return text
    }

    /// Downloads remote script text so MusicFree plugins can be identified
    /// before a 洛雪 preview is attempted. The error mapping mirrors
    /// `LXSourceManager` so existing download failures keep their messages.
    private func downloadRemoteScript(_ url: URL) async throws -> String {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw LXImportError.invalidURL
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("RoyMMusic-LX-Importer", forHTTPHeaderField: "User-Agent")
        let data: Data
        do {
            let (body, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse,
               !(200..<300).contains(http.statusCode) {
                throw LXImportError.downloadFailed("HTTP \(http.statusCode)")
            }
            data = body
        } catch let error as LXImportError {
            throw error
        } catch {
            throw LXImportError.downloadFailed(error.localizedDescription)
        }
        guard data.count <= LXSourceManager.maxScriptBytes else {
            throw LXImportError.tooLarge
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw LXImportError.invalidText
        }
        return text
    }

    private func loadSingleScriptFile(_ url: URL) {
        do {
            let text = try readScriptFile(url)
            scriptText = text
            importedFileName = url.lastPathComponent
            mode = .paste
            pendingPreview = nil
            batchEntries = []
            batchResultRows = []
            validationError = MusicFreeContentDetector.isPlugin(text)
                ? MusicFreeContentGuidance.notLXSource
                : nil
            Haptic.light()
        } catch {
            validationError = String(
                localized: "读取脚本失败：\(error.localizedDescription)"
            )
        }
    }

    private func analyzeBatch(_ drafts: [BatchFileDraft]) {
        guard !isImporting else { return }
        Haptic.light()
        validationError = nil
        pendingPreview = nil
        batchEntries = []
        batchResultRows = []
        isImporting = true
        Task { @MainActor in
            defer {
                isImporting = false
                batchProgressText = nil
            }
            var collected: [BatchFilePreview] = []
            for (index, draft) in drafts.enumerated() {
                batchProgressText = String(
                    localized: "正在检查 \(index + 1)/\(drafts.count)：\(draft.fileName)"
                )
                if let text = draft.text, MusicFreeContentDetector.isPlugin(text) {
                    collected.append(
                        BatchFilePreview(
                            fileName: draft.fileName,
                            preview: nil,
                            errorMessage: MusicFreeContentGuidance.notLXSource
                        )
                    )
                    batchEntries = collected
                    continue
                }
                if let text = draft.text {
                    do {
                        let preview = try await lxSources.previewScript(
                            text: text,
                            sourceLabel: draft.fileName,
                            sourceURL: nil,
                            fileName: draft.fileName
                        )
                        collected.append(
                            BatchFilePreview(
                                fileName: draft.fileName,
                                preview: preview,
                                errorMessage: nil
                            )
                        )
                    } catch {
                        collected.append(
                            BatchFilePreview(
                                fileName: draft.fileName,
                                preview: nil,
                                errorMessage: error.localizedDescription
                            )
                        )
                    }
                } else {
                    collected.append(
                        BatchFilePreview(
                            fileName: draft.fileName,
                            preview: nil,
                            errorMessage: draft.readError ?? String(localized: "读取脚本失败")
                        )
                    )
                }
                batchEntries = collected
            }
        }
    }

    private func confirmBatchImport() {
        guard !isImporting else { return }
        let entries = batchEntries
        let requests = entries.compactMap { entry -> LXScriptImportRequest? in
            guard let preview = entry.preview else { return nil }
            return LXScriptImportRequest(
                label: entry.fileName,
                text: preview.rawScript,
                sourceURL: preview.sourceURL
            )
        }
        guard !requests.isEmpty else { return }
        Haptic.light()
        isImporting = true
        validationError = nil
        Task { @MainActor in
            defer { isImporting = false }
            let summary = await lxSources.importScripts(requests)
            var importedIDs: [UUID] = []
            for entry in summary.entries where entry.succeeded {
                guard let name = entry.name,
                      let id = lxSources.items.first(
                          where: { $0.record.metadata.name == name }
                      )?.id,
                      !importedIDs.contains(id) else {
                    continue
                }
                importedIDs.append(id)
            }
            triggerHealthChecks(for: importedIDs)
            var rows: [BatchImportRow] = []
            var importIndex = 0
            for entry in entries {
                if entry.preview != nil {
                    if importIndex < summary.entries.count {
                        let result = summary.entries[importIndex]
                        if result.succeeded {
                            rows.append(
                                BatchImportRow(
                                    label: entry.fileName,
                                    succeeded: true,
                                    detail: String(
                                        localized: "已导入「\(result.name ?? entry.fileName)」v\(result.version ?? "")"
                                    )
                                )
                            )
                        } else {
                            rows.append(
                                BatchImportRow(
                                    label: entry.fileName,
                                    succeeded: false,
                                    detail: result.message ?? String(localized: "导入失败")
                                )
                            )
                        }
                    } else {
                        rows.append(
                            BatchImportRow(
                                label: entry.fileName,
                                succeeded: false,
                                detail: String(localized: "导入结果缺失")
                            )
                        )
                    }
                    importIndex += 1
                } else {
                    rows.append(
                        BatchImportRow(
                            label: entry.fileName,
                            succeeded: false,
                            detail: entry.errorMessage ?? String(localized: "检查失败")
                        )
                    )
                }
            }
            // Every previewable entry is represented in the summary, including
            // preview failures that were never attempted.
            if importIndex < summary.entries.count {
                for result in summary.entries[importIndex...] {
                    rows.append(
                        BatchImportRow(
                            label: result.label,
                            succeeded: result.succeeded,
                            detail: result.succeeded
                                ? String(
                                    localized: "已导入「\(result.name ?? result.label)」v\(result.version ?? "")"
                                )
                                : (result.message ?? String(localized: "导入失败"))
                        )
                    )
                }
            }
            batchEntries = []
            batchResultRows = rows
            let successCount = rows.filter { $0.succeeded }.count
            let failureCount = rows.count - successCount
            if failureCount == 0 {
                Haptic.success()
                app.showToast(
                    String(localized: "已导入 \(successCount) 个 JS 音源"),
                    icon: "curlybraces"
                )
            } else {
                Haptic.warning()
                app.showToast(
                    String(localized: "批量导入完成：成功 \(successCount) 个，失败 \(failureCount) 个"),
                    icon: "exclamationmark.triangle"
                )
            }
        }
    }

    /// Probes freshly imported scripts without blocking the import summary.
    /// A single import rechecks just that script; a larger batch rechecks all
    /// enabled sources so every newly imported entry is covered.
    private func triggerHealthChecks(for ids: [UUID]) {
        guard !ids.isEmpty else { return }
        if ids.count == 1, let id = ids.first {
            sourceHealth.startCheckSource(
                kind: .lx,
                sourceID: id.uuidString
            )
        } else {
            sourceHealth.startCheckAll()
        }
    }

    private func resetBatchPreview() {
        batchEntries = []
        batchResultRows = []
        batchProgressText = nil
        validationError = nil
    }

    private func finishBatchSummary() {
        let allSucceeded = !batchResultRows.isEmpty && batchResultRows.allSatisfy { $0.succeeded }
        batchResultRows = []
        batchEntries = []
        if allSucceeded {
            dismiss()
        }
    }

    private func handleFileSelection(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            if (error as NSError).code == NSUserCancelledError { return }
            validationError = String(
                localized: "无法选择文件：\(error.localizedDescription)"
            )
        case .success(let urls):
            guard !urls.isEmpty else { return }
            validationError = nil
            if urls.count == 1 {
                loadSingleScriptFile(urls[0])
            } else {
                let drafts = urls.map { url -> BatchFileDraft in
                    do {
                        return BatchFileDraft(
                            fileName: url.lastPathComponent,
                            text: try readScriptFile(url),
                            readError: nil
                        )
                    } catch {
                        return BatchFileDraft(
                            fileName: url.lastPathComponent,
                            text: nil,
                            readError: String(
                                localized: "读取脚本失败：\(error.localizedDescription)"
                            )
                        )
                    }
                }
                analyzeBatch(drafts)
            }
        }
    }
}

private struct BatchFileDraft {
    let fileName: String
    let text: String?
    let readError: String?
}

private struct BatchFilePreview: Identifiable {
    let id = UUID()
    let fileName: String
    let preview: LXScriptImportPreview?
    let errorMessage: String?
}

private struct BatchImportRow: Identifiable {
    let id = UUID()
    let label: String
    let succeeded: Bool
    let detail: String
}
