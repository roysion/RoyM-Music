import SwiftUI
import Foundation
import UIKit
import UniformTypeIdentifiers

struct AddSourceView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var sourceHealth: SourceHealthCenter

    let editingSource: MusicSourceConfig?

    init(editingSource: MusicSourceConfig? = nil) {
        self.editingSource = editingSource
    }

    @State private var mode: ImportMode = .paste
    @State private var jsonText = ""
    @State private var remoteURL = ""
    @State private var preview: MusicSourceConfig?
    @State private var validationError: String?
    @State private var validationTask: Task<Void, Never>?
    @State private var isFetchingURL = false
    @State private var showFileImporter = false
    @State private var showGuide = false

    enum ImportMode: String, CaseIterable, Identifiable {
        case paste
        case url
        case file

        var id: String { rawValue }

        var title: String {
            switch self {
            case .paste: return String(localized: "粘贴 JSON")
            case .url: return String(localized: "从链接导入")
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

                        modeContent

                        if let validationError {
                            errorBanner(validationError)
                        }

                        if let preview {
                            previewCard(preview)
                        }

                        PrimaryButton(
                            title: editingSource == nil ? "保存并启用音源" : "保存修改",
                            icon: "checkmark",
                            expand: true
                        ) {
                            save()
                        }
                        .disabled(preview == nil)
                        .opacity(preview == nil ? 0.45 : 1)

                        Text("配置只会保存在这台设备上。保存前会校验线路、接口字段和 id，校验不会主动联网测试线路。")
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
            .navigationTitle(
                editingSource == nil
                    ? String(localized: "添加 JSON 音源")
                    : String(localized: "编辑 JSON 音源")
            )
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") {
                        dismiss()
                    }
                    .font(LXFont.body(14, weight: .medium))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("格式说明") {
                        showGuide = true
                    }
                    .font(LXFont.body(14, weight: .semibold))
                }
            }
            .task {
                prepareInitialState()
            }
            .onChange(of: jsonText) { _, _ in
                scheduleValidation()
            }
            .onChange(of: mode) { _, newMode in
                validationTask?.cancel()
                if newMode == .paste {
                    validateNow()
                } else {
                    validationError = nil
                }
            }
            .sheet(isPresented: $showGuide) {
                SourceGuideView()
            }
            .fileImporter(
                isPresented: $showFileImporter,
                // Some Files providers report JSON with a dynamic UTI that
                // does not conform to public.json; accept data and validate
                // the UTF-8/JSON content in handleFileSelection instead.
                allowedContentTypes: [.data],
                allowsMultipleSelection: false
            ) { result in
                handleFileSelection(result)
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    // MARK: - Intro

    private var intro: some View {
        HStack(alignment: .top, spacing: 12) {
            SourceIcon(symbol: "curlybraces", tint: settings.settings.accent.primary, size: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text("导入 JSON 音源")
                    .font(LXFont.body(16, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)
                Text("填写或导入一个 JSON 音源配置。应用会把它转换为搜索、播放、歌词请求，并在多条线路之间自动选路。洛雪 JS 与 MusicFree 音源请使用各自专属入口导入。")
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
        case .paste:
            pasteEditor
        case .url:
            urlImportContent
        case .file:
            fileImportContent
        }
    }

    private var pasteEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if jsonText.lxTrimmed.isEmpty {
                    smallAction("示例模板", icon: "doc.on.doc") {
                        Haptic.light()
                        jsonText = MusicSourceConfig.sampleJSON
                    }
                }

                smallAction("粘贴剪贴板", icon: "doc.on.clipboard") {
                    pasteFromClipboard()
                }

                if !jsonText.lxTrimmed.isEmpty {
                    smallAction("清空", icon: "xmark") {
                        jsonText = ""
                    }
                }

                Spacer(minLength: 0)
            }

            ZStack(alignment: .topLeading) {
                if jsonText.lxTrimmed.isEmpty {
                    Text("在这里粘贴音源 JSON 配置…")
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(LXPalette.textTertiary)
                        .padding(.top, 15)
                        .padding(.leading, 14)
                        .allowsHitTesting(false)
                }

                TextEditor(text: $jsonText)
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(LXPalette.textPrimary)
                    .scrollContentBackground(.hidden)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .padding(8)
                    .frame(height: 400)
            }
            .background {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(LXPalette.card.opacity(0.56))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(LXPalette.stroke, lineWidth: 0.8)
            }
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
    }

    private var urlImportContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("填写一个返回 JSON 音源配置的 http/https 地址。成功获取后会进入「粘贴 JSON」模式，你可以检查并编辑后再保存。")
                .font(LXFont.caption(12))
                .foregroundStyle(LXPalette.textSecondary)
                .lineSpacing(3)

            HStack(spacing: 10) {
                Image(systemName: "link")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(LXPalette.textTertiary)

                TextField("https://example.com/source.json", text: $remoteURL)
                    .font(LXFont.body(14))
                    .foregroundStyle(LXPalette.textPrimary)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .onSubmit { importFromURL() }

                if isFetchingURL {
                    ProgressView()
                        .tint(LXPalette.textSecondary)
                        .scaleEffect(0.75)
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 52)
            .background {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(LXPalette.card.opacity(0.56))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(LXPalette.stroke, lineWidth: 0.8)
            }

            if isFetchingURL {
                HStack(spacing: 8) {
                    ProgressView()
                        .tint(.white)
                    Text("正在获取配置…")
                        .font(LXFont.body(15, weight: .semibold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(Capsule().fill(settings.settings.accent.gradient))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))
            } else {
                PrimaryButton(title: "导入并校验", icon: "arrow.down.circle", expand: true) {
                    importFromURL()
                }
            }

            Text("应用不会在后台自动更新配置；需要更新时，重新导入并覆盖即可。")
                .font(LXFont.caption(11))
                .foregroundStyle(LXPalette.textTertiary)
        }
        .padding(16)
        .lxGlass(radius: 24)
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

                    Text("选择 JSON 配置文件")
                        .font(LXFont.body(15, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)

                    Text("从「文件」App 选择 .json 或 .txt 配置文件，导入后可以继续编辑。")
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

            Text("也可以直接把 JSON 文本复制到剪贴板，然后使用「粘贴 JSON」模式。")
                .font(LXFont.caption(11))
                .foregroundStyle(LXPalette.textTertiary)
                .multilineTextAlignment(.center)
        }
    }

    // MARK: - Preview and errors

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

    private func previewCard(_ source: MusicSourceConfig) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                SourceIcon(symbol: source.iconSymbol, tint: Color(hex: source.tintHex), size: 44)

                VStack(alignment: .leading, spacing: 3) {
                    Text(source.name)
                        .font(LXFont.body(16, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                        .lineLimit(1)
                    Text("id: \(source.id) · v\(source.version)")
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.textTertiary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                CapsuleTag(text: "配置有效", icon: "checkmark.circle.fill", tint: LXPalette.success, filled: true)
            }

            if !source.summary.isEmpty {
                Text(source.summary)
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            FlowLayout(spacing: 6, lineSpacing: 6) {
                CapsuleTag(
                    text: String(localized: "\(source.mirrors.count) 条线路"),
                    icon: "network",
                    tint: LXPalette.textSecondary
                )

                ForEach(source.qualities) { quality in
                    CapsuleTag(text: quality.shortLabel, tint: LXPalette.textSecondary)
                }

                if source.endpoints.lyric != nil {
                    CapsuleTag(text: "歌词接口", icon: "quote.bubble", tint: LXPalette.textSecondary)
                }

                CapsuleTag(
                    text: source.endpoints.health == nil ? "默认健康检查" : "自定义健康检查",
                    icon: "heart.text.square",
                    tint: LXPalette.textSecondary
                )
            }
        }
        .padding(16)
        .lxGlass(radius: 24)
    }

    // MARK: - Initial state and validation

    private func prepareInitialState() {
        guard let editingSource, jsonText.isEmpty else { return }
        jsonText = editingSource.prettyJSON
        validateNow()
    }

    private func pasteFromClipboard() {
        guard let text = UIPasteboard.general.string, !text.isBlank else {
            validationError = String(localized: "剪贴板里没有可用的文本。")
            preview = nil
            return
        }
        Haptic.light()
        jsonText = text
    }

    private func scheduleValidation() {
        validationTask?.cancel()
        guard !jsonText.lxTrimmed.isEmpty else {
            preview = nil
            validationError = nil
            return
        }
        validationTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 320_000_000)
            guard !Task.isCancelled else { return }
            validateNow()
        }
    }

    private func validateNow() {
        let text = jsonText.lxTrimmed
        guard !text.isEmpty else {
            preview = nil
            validationError = nil
            return
        }

        if looksLikeLXScript(text) {
            preview = nil
            validationError = String(
                localized: "这是洛雪 JS 音源，不属于 JSON 音源。请关闭当前页面，在「音源」页的「洛雪 JS 音源」卡片中导入。"
            )
            return
        }

        switch MusicFreeContentDetector.kind(of: text) {
        case .subscription, .plugin:
            preview = nil
            validationError = MusicFreeContentGuidance.notJSONSource
            return
        case .none:
            break
        }

        do {
            let data = Data(text.utf8)
            let decoded = try JSONDecoder().decode(MusicSourceConfig.self, from: data)
            let normalized = try decoded.validated()

            if let editingSource {
                guard normalized.id == editingSource.id else {
                    throw SourceValidationError.invalid(
                        String(localized: "编辑音源时不能修改 id（当前为「\(editingSource.id)」）。")
                    )
                }
            } else if registry.source(withID: normalized.id) != nil {
                throw SourceValidationError.invalid(
                    String(localized: "音源 id「\(normalized.id)」已存在。请换一个 id，或在音源详情中编辑现有音源。")
                )
            }

            preview = normalized
            validationError = nil
        } catch let error as DecodingError {
            preview = nil
            validationError = describe(error)
        } catch {
            preview = nil
            validationError = error.localizedDescription
        }
    }

    private func describe(_ error: DecodingError) -> String {
        func path(_ context: DecodingError.Context) -> String {
            context.codingPath.map { $0.stringValue }.joined(separator: ".")
        }

        switch error {
        case .keyNotFound(let key, let context):
            let parent = path(context)
            if parent.isEmpty {
                return String(localized: "缺少必填字段「\(key.stringValue)」。")
            }
            return String(localized: "缺少必填字段「\(key.stringValue)」（位于「\(parent)」内）。")
        case .typeMismatch(_, let context):
            let parent = path(context)
            return parent.isEmpty
                ? String(localized: "配置字段类型不正确。")
                : String(localized: "字段「\(parent)」的类型不正确。")
        case .valueNotFound(_, let context):
            let parent = path(context)
            return parent.isEmpty
                ? String(localized: "配置缺少必要的值。")
                : String(localized: "字段「\(parent)」缺少值。")
        case .dataCorrupted(let context):
            return String(localized: "JSON 格式不正确：\(context.debugDescription)")
        @unknown default:
            return String(localized: "配置解析失败，请检查 JSON 格式。")
        }
    }

    // MARK: - Importing

    private func importFromURL() {
        let trimmed = remoteURL.lxTrimmed
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            validationError = String(localized: "请输入有效的 http/https 配置地址。")
            preview = nil
            return
        }
        Haptic.light()
        isFetchingURL = true
        Task { @MainActor in
            defer { isFetchingURL = false }
            do {
                var request = URLRequest(url: url)
                request.timeoutInterval = 15
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    throw SourceValidationError.invalid(
                        String(localized: "配置地址返回 HTTP \(http.statusCode)。")
                    )
                }
                guard data.count <= 1_500_000 else {
                    throw SourceValidationError.invalid(
                        String(localized: "配置文件过大（超过 1.5 MB）。")
                    )
                }
                guard let text = String(data: data, encoding: .utf8) else {
                    throw SourceValidationError.invalid(
                        String(localized: "配置文件不是有效的 UTF-8 文本。")
                    )
                }
                guard !text.lxTrimmed.isEmpty else {
                    throw SourceValidationError.invalid(
                        String(localized: "配置地址返回了空内容。")
                    )
                }
                if looksLikeLXScript(text) {
                    preview = nil
                    validationError = String(
                        localized: "这是洛雪 JS 音源，不属于 JSON 音源。请关闭当前页面，在「音源」页的「洛雪 JS 音源」卡片中导入。"
                    )
                    return
                }
                if MusicFreeContentDetector.kind(of: text) != .none {
                    preview = nil
                    validationError = MusicFreeContentGuidance.notJSONSource
                    return
                }
                if url.pathExtension.lowercased() == "js" {
                    preview = nil
                    validationError = String(
                        localized: "这是 JavaScript 文件，不属于 JSON 音源。请关闭当前页面，在「音源」页的「洛雪 JS 音源」卡片中导入。"
                    )
                    return
                }
                jsonText = text
                mode = .paste
                Haptic.success()
            } catch {
                preview = nil
                validationError = String(
                    localized: "获取配置失败：\(error.localizedDescription)"
                )
            }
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
            guard let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
            }
            do {
                let data = try Data(contentsOf: url)
                guard data.count <= 1_500_000 else {
                    throw SourceValidationError.invalid(
                        String(localized: "配置文件过大（超过 1.5 MB）。")
                    )
                }
                guard let text = String(data: data, encoding: .utf8) else {
                    throw SourceValidationError.invalid(
                        String(localized: "配置文件不是有效的 UTF-8 文本。")
                    )
                }
                if looksLikeLXScript(text) {
                    preview = nil
                    validationError = String(
                        localized: "这是洛雪 JS 音源，不属于 JSON 音源。请关闭当前页面，在「音源」页的「洛雪 JS 音源」卡片中导入。"
                    )
                    return
                }
                switch MusicFreeContentDetector.kind(of: text) {
                case .subscription, .plugin:
                    preview = nil
                    validationError = MusicFreeContentGuidance.notJSONSource
                    return
                case .none:
                    break
                }
                jsonText = text
                mode = .paste
                Haptic.success()
            } catch {
                preview = nil
                validationError = String(
                    localized: "读取配置失败：\(error.localizedDescription)"
                )
            }
        }
    }

    private func looksLikeLXScript(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("{"), !trimmed.hasPrefix("[") else {
            return false
        }
        if trimmed.contains("@name") {
            return true
        }
        return trimmed.contains("globalThis.lx")
            || trimmed.contains("globalThis['lx']")
            || trimmed.contains("globalThis[\"lx\"]")
    }

    private func save() {
        guard let sourceToSave = preview else { return }
        do {
            let saved = try registry.save(sourceToSave, editingID: editingSource?.id)
            Haptic.success()
            app.showToast(
                editingSource == nil
                    ? String(localized: "已添加音源「\(saved.name)」")
                    : String(localized: "已保存音源「\(saved.name)」"),
                icon: "antenna.radiowaves.left.and.right"
            )
            dismiss()
            sourceHealth.startCheckSource(kind: .json, sourceID: saved.id)
            Task {
                await registry.refreshHealth(force: true, sourceID: saved.id)
            }
        } catch {
            preview = nil
            validationError = error.localizedDescription
        }
    }
}
