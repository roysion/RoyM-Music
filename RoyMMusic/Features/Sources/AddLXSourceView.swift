import SwiftUI
import Foundation
import UIKit
import UniformTypeIdentifiers

struct AddLXSourceView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var lxSources: LXSourceManager

    @State private var mode: ImportMode = .url
    @State private var remoteURL = ""
    @State private var scriptText = ""
    @State private var importedFileName: String?
    @State private var validationError: String?
    @State private var isImporting = false
    @State private var showFileImporter = false

    enum ImportMode: String, CaseIterable, Identifiable {
        case url
        case paste
        case file

        var id: String { rawValue }

        var title: String {
            switch self {
            case .url: return "从链接导入"
            case .paste: return "粘贴脚本"
            case .file: return "从文件导入"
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
            }
            .fileImporter(
                isPresented: $showFileImporter,
                // Use the broad data type: some Files providers report .js
                // scripts with a private/dynamic UTI that does not conform to
                // public.plain-text or public.source-code, which left the
                // document picker's files greyed out and the confirm button
                // disabled. We validate UTF-8 and size after selection.
                allowedContentTypes: [.data],
                allowsMultipleSelection: false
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
                Text("兼容洛雪音乐自定义源协议，目前使用脚本的 musicUrl 动作解析播放地址。导入时会立即初始化并检查支持的平台。")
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
                    .onSubmit { importFromURL() }
                    .disabled(isImporting)

                Button {
                    pasteRemoteURL()
                } label: {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(LXPalette.textSecondary)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(.ultraThinMaterial))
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
                importingBanner(text: "正在下载并初始化脚本…")
            } else {
                PrimaryButton(title: "下载并导入", icon: "arrow.down.circle", expand: true) {
                    importFromURL()
                }
                .disabled(remoteURL.lxTrimmed.isEmpty)
                .opacity(remoteURL.lxTrimmed.isEmpty ? 0.45 : 1)
            }

            Text("导入前会校验脚本元数据与平台声明；不兼容的 JSON 音源请返回上一页，使用「添加 JSON 音源」。")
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
                PrimaryButton(title: "导入并启用", icon: "checkmark.circle", expand: true) {
                    importFromPaste()
                }
                .disabled(scriptText.lxTrimmed.isEmpty)
                .opacity(scriptText.lxTrimmed.isEmpty ? 0.45 : 1)
            }
        }
    }

    private var fileImportContent: some View {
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

                    Text("从「文件」App 选择 .js、.txt 或其他纯文本脚本，读取后会切换到「粘贴脚本」模式，确认内容后再导入。")
                        .font(LXFont.caption(12))
                        .foregroundStyle(LXPalette.textSecondary)
                        .multilineTextAlignment(.center)
                        .lineSpacing(3)
                        .padding(.horizontal, 14)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 34)
                .lxGlass(radius: 24)
            }
            .buttonStyle(PressableButtonStyle(scale: 0.99))
            .disabled(isImporting)

            Text("也可以复制脚本内容后，使用「粘贴脚本」模式。")
                .font(LXFont.caption(11))
                .foregroundStyle(LXPalette.textTertiary)
                .multilineTextAlignment(.center)
        }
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
                Text(title)
                    .font(LXFont.caption(11, weight: .semibold))
            }
            .foregroundStyle(LXPalette.textPrimary)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Capsule().fill(.ultraThinMaterial))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 0.8))
        }
        .buttonStyle(PressableButtonStyle(scale: 0.96))
        .disabled(isImporting)
    }

    private func importingBanner(text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                .tint(.white)
            Text(text)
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
            Text(message)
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
            validationError = "剪贴板里没有可用的链接。"
            return
        }
        remoteURL = text.trimmingCharacters(in: .whitespacesAndNewlines)
        validationError = nil
        Haptic.light()
    }

    private func pasteFromClipboard() {
        guard let text = UIPasteboard.general.string, !text.isBlank else {
            validationError = "剪贴板里没有可用的脚本内容。"
            return
        }
        scriptText = text
        importedFileName = nil
        validationError = nil
        Haptic.light()
    }

    private func importFromURL() {
        guard !isImporting else { return }
        let trimmed = remoteURL.lxTrimmed
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            validationError = "请输入有效的 http 或 https 链接。"
            return
        }
        Haptic.light()
        isImporting = true
        validationError = nil
        Task { @MainActor in
            defer { isImporting = false }
            do {
                let record = try await lxSources.importScript(from: url)
                Haptic.success()
                app.showToast("已导入 JS 音源「\(record.metadata.name)」", icon: "curlybraces")
                dismiss()
            } catch {
                validationError = error.localizedDescription
            }
        }
    }

    private func importFromPaste() {
        guard !isImporting else { return }
        let text = scriptText
        guard !text.lxTrimmed.isEmpty else {
            validationError = "请先粘贴脚本内容。"
            return
        }
        Haptic.light()
        isImporting = true
        validationError = nil
        Task { @MainActor in
            defer { isImporting = false }
            do {
                let record = try await lxSources.importScript(text: text)
                Haptic.success()
                app.showToast("已导入 JS 音源「\(record.metadata.name)」", icon: "curlybraces")
                dismiss()
            } catch {
                validationError = error.localizedDescription
            }
        }
    }

    private func handleFileSelection(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            if (error as NSError).code == NSUserCancelledError { return }
            validationError = "无法选择文件：\(error.localizedDescription)"
        case .success(let urls):
            guard let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
            }
            do {
                let data = try Data(contentsOf: url)
                guard data.count <= 2_000_000 else {
                    throw LXImportError.tooLarge
                }
                guard let text = String(data: data, encoding: .utf8) else {
                    throw LXImportError.invalidText
                }
                scriptText = text
                importedFileName = url.lastPathComponent
                mode = .paste
                validationError = nil
                Haptic.light()
            } catch {
                validationError = "读取脚本失败：\(error.localizedDescription)"
            }
        }
    }
}
