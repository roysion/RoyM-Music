import SwiftUI
import Foundation

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var updates: UpdateManager

    @State private var showResetConfirm = false
    @State private var showGuide = false
    @State private var showLegal = false
    @State private var cacheCleared = false
    @State private var versionCheckMessage: String?

    private var version: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.5.1"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    var body: some View {
        ZStack {
            AuroraBackground()

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    topBar
                    banner
                    playbackSection
                    appearanceSection
                    lyricsSection
                    audioSection
                    storageSection
                    dataSection
                    aboutSection
                    footer
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 30)
            }
            .scrollIndicators(.hidden)
        }
        .preferredColorScheme(settings.settings.appearance.colorScheme)
        .sheet(isPresented: $showGuide) {
            SourceGuideView()
        }
        .sheet(isPresented: $showLegal) {
            UsageStatementView()
        }
        .confirmationDialog(
            "重置所有数据？",
            isPresented: $showResetConfirm,
            titleVisibility: .visible
        ) {
            Button("重置", role: .destructive) {
                resetAll()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清空音源、歌单、收藏、播放记录、下载文件、本地音乐与全部设置，且无法恢复。")
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    // MARK: - Top

    private var topBar: some View {
        HStack(alignment: .center) {
            Text("设置")
                .font(LXFont.display(32))
                .foregroundStyle(LXPalette.textPrimary)
            Spacer()
            LXIconButton(systemName: "xmark", size: 40) {
                dismiss()
            }
            .accessibilityLabel("关闭设置")
        }
    }

    private var banner: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(settings.settings.accent.gradient)
                        .frame(width: 62, height: 62)
                    Circle()
                        .strokeBorder(Color.white.opacity(0.35), lineWidth: 1)
                        .frame(width: 62, height: 62)
                    Image(systemName: "music.note")
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .shadow(color: Color.black.opacity(0.18), radius: 4, x: 0, y: 2)
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.9))
                        .offset(x: 22, y: -22)
                }
                .shadow(color: settings.settings.accent.primary.opacity(0.35), radius: 16, x: 0, y: 8)

                VStack(alignment: .leading, spacing: 4) {
                    Text("RoyM音乐")
                        .font(LXFont.display(26))
                        .foregroundStyle(LXPalette.textPrimary)
                    Text("v\(version) · 原生 SwiftUI 音乐播放器")
                        .font(LXFont.caption(12))
                        .foregroundStyle(LXPalette.textSecondary)
                }
                Spacer(minLength: 0)
            }

            Text("把喜欢的音乐留在身边。多音源聚合、自动选路、歌词、歌单与离线下载，数据只保存在这台设备上。")
                .font(LXFont.body(13))
                .foregroundStyle(LXPalette.textSecondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                CapsuleTag(text: "无广告", icon: "checkmark", tint: LXPalette.success)
                CapsuleTag(text: "无账号", icon: "person.crop.circle", tint: LXPalette.success)
                CapsuleTag(text: "本地存储", icon: "internaldrive", tint: LXPalette.success)
            }
        }
        .padding(18)
        .lxGlass(radius: 30)
    }

    // MARK: - Playback

    private var playbackSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("播放")
            VStack(spacing: 0) {
                SettingRow(
                    icon: "waveform",
                    tint: settings.settings.accent.primary,
                    title: "默认音质",
                    subtitle: "优先请求所选音质，不可用时自动降级"
                ) {
                    Menu {
                        ForEach(AudioQuality.allCases) { quality in
                            Button {
                                settings.settings.preferredQuality = quality
                                Haptic.selection()
                            } label: {
                                Label(
                                    "\(quality.title) · \(quality.shortLabel)",
                                    systemImage: quality == settings.settings.preferredQuality ? "checkmark" : qualityIcon(quality)
                                )
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(settings.settings.preferredQuality.title)
                                .font(LXFont.caption(12, weight: .semibold))
                            Text(settings.settings.preferredQuality.shortLabel)
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(settings.settings.accent.primary.opacity(0.16)))
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(LXPalette.textTertiary)
                        }
                        .foregroundStyle(settings.settings.accent.primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(settings.settings.accent.primary.opacity(0.10)))
                    }
                }

                divider

                SettingRow(
                    icon: "bolt.fill",
                    tint: settings.settings.accent.primary,
                    title: "自动最优线路",
                    subtitle: "测速选取最快线路，失败时自动切换"
                ) {
                    Toggle("", isOn: $registry.autoRoute)
                        .labelsHidden()
                        .tint(settings.settings.accent.primary)
                        .accessibilityLabel("自动最优线路")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .lxGlass(radius: 26)
        }
    }

    private func qualityIcon(_ quality: AudioQuality) -> String {
        switch quality {
        case .standard: return "cellularbars"
        case .high: return "waveform"
        case .lossless: return "opticaldisc"
        case .hiRes: return "waveform.badge.plus"
        }
    }

    // MARK: - Appearance

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("外观")
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    iconTile("paintbrush.fill", tint: Color(hex: "#A78BFA"))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("外观模式")
                            .font(LXFont.body(14, weight: .semibold))
                            .foregroundStyle(LXPalette.textPrimary)
                        Text("跟随系统、浅色或深色")
                            .font(LXFont.caption(11))
                            .foregroundStyle(LXPalette.textSecondary)
                    }
                    Spacer(minLength: 0)
                }

                PillSegmentedControl(
                    options: AppearanceMode.allCases,
                    selection: $settings.settings.appearance,
                    title: { $0.title }
                )

                divider

                HStack(spacing: 12) {
                    iconTile("paintpalette.fill", tint: settings.settings.accent.primary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("主题色")
                            .font(LXFont.body(14, weight: .semibold))
                            .foregroundStyle(LXPalette.textPrimary)
                        Text("当前：\(settings.settings.accent.title)")
                            .font(LXFont.caption(11))
                            .foregroundStyle(LXPalette.textSecondary)
                    }
                    Spacer(minLength: 0)
                }

                FlowLayout(spacing: 4, lineSpacing: 4) {
                    ForEach(AccentTheme.allCases) { theme in
                        accentSwatch(theme)
                    }
                }

                Text("主题色会应用到按钮、进度条、选中状态与背景极光。")
                    .font(LXFont.caption(10.5))
                    .foregroundStyle(LXPalette.textTertiary)
            }
            .padding(16)
            .lxGlass(radius: 26)
        }
    }

    private func accentSwatch(_ theme: AccentTheme) -> some View {
        let selected = settings.settings.accent == theme
        return Button {
            Haptic.selection()
            withAnimation(.easeInOut(duration: 0.25)) {
                settings.settings.accent = theme
            }
        } label: {
            ZStack {
                if selected {
                    Circle()
                        .strokeBorder(LXPalette.textPrimary.opacity(0.75), lineWidth: 1.5)
                        .frame(width: 44, height: 44)
                }
                Circle()
                    .fill(theme.gradient)
                    .frame(width: 34, height: 34)
                    .overlay {
                        if selected {
                            Image(systemName: "checkmark")
                                .font(.system(size: 12, weight: .heavy))
                                .foregroundStyle(.white)
                                .shadow(color: Color.black.opacity(0.22), radius: 2, x: 0, y: 1)
                        }
                    }
                    .shadow(color: theme.primary.opacity(0.35), radius: 7, x: 0, y: 3)
            }
            .frame(width: 46, height: 46)
        }
        .buttonStyle(PressableButtonStyle(scale: 0.92))
        .accessibilityLabel("主题色 \(theme.title)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - Lyrics

    private var lyricsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("歌词")
            VStack(spacing: 0) {
                SettingRow(
                    icon: "quote.bubble.fill",
                    tint: Color(hex: "#38BDF8"),
                    title: "显示歌词翻译",
                    subtitle: "当歌词接口返回翻译时，在原文下方显示"
                ) {
                    Toggle("", isOn: $settings.settings.showTranslation)
                        .labelsHidden()
                        .tint(settings.settings.accent.primary)
                        .accessibilityLabel("显示歌词翻译")
                }

                divider

                SettingRow(
                    icon: "globe",
                    tint: Color(hex: "#38BDF8"),
                    title: "在线歌词",
                    subtitle: "音源没有提供歌词时，从 LRCLIB 在线歌词库获取同步歌词；关闭后只使用音源自带歌词"
                ) {
                    Toggle("", isOn: $settings.settings.useOnlineLyrics)
                        .labelsHidden()
                        .tint(settings.settings.accent.primary)
                        .accessibilityLabel("在线歌词")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .lxGlass(radius: 26)
        }
    }

    // MARK: - Audio

    private var audioSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("音效与播放")
            VStack(spacing: 0) {
                SettingRow(
                    icon: "waveform",
                    tint: settings.settings.accent.primary,
                    title: "音效预设",
                    subtitle: "均衡器、低音、人声、现场与 3D 环绕"
                ) {
                    Menu {
                        ForEach(AudioEffectPreset.allCases) { preset in
                            Button {
                                settings.settings.audioEffect = preset
                                Haptic.selection()
                            } label: {
                                if settings.settings.audioEffect == preset {
                                    Label(preset.title, systemImage: "checkmark")
                                } else {
                                    Text(preset.title)
                                }
                            }
                        }
                    } label: {
                        Text(settings.settings.audioEffect.title)
                            .font(LXFont.caption(12, weight: .semibold))
                            .foregroundStyle(settings.settings.accent.primary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(Capsule().fill(settings.settings.accent.primary.opacity(0.14)))
                    }
                }

                divider

                SettingRow(
                    icon: "dial.medium.fill",
                    tint: settings.settings.accent.primary,
                    title: "音效强度",
                    subtitle: "增强或减弱均衡器、混响与 3D 环绕效果"
                ) {
                    HStack(spacing: 8) {
                        Slider(
                            value: $settings.settings.audioEffectIntensity,
                            in: 0.5...1.5,
                            step: 0.05
                        )
                        .frame(width: 118)
                        .tint(settings.settings.accent.primary)
                        .accessibilityLabel("音效强度")

                        Text(String(format: "%.2f×", settings.settings.audioEffectIntensity))
                            .font(LXFont.caption(11, weight: .semibold))
                            .foregroundStyle(LXPalette.textSecondary)
                            .monospacedDigit()
                            .frame(width: 40, alignment: .trailing)
                    }
                }

                divider

                SettingRow(
                    icon: "slider.horizontal.3",
                    tint: Color(hex: "#38BDF8"),
                    title: "音量均衡",
                    subtitle: "自动平滑不同音源与歌曲之间的响度"
                ) {
                    Toggle("", isOn: $settings.settings.normalizationEnabled)
                        .labelsHidden()
                        .tint(settings.settings.accent.primary)
                        .accessibilityLabel("音量均衡")
                }

                divider

                SettingRow(
                    icon: "arrow.left.arrow.right",
                    tint: Color(hex: "#8B5CF6"),
                    title: "交叉淡入淡出",
                    subtitle: "歌曲切换时淡出当前歌曲并淡入下一首"
                ) {
                    Toggle("", isOn: $settings.settings.crossfadeEnabled)
                        .labelsHidden()
                        .tint(settings.settings.accent.primary)
                        .accessibilityLabel("交叉淡入淡出")
                }

                if settings.settings.crossfadeEnabled {
                    divider

                    SettingRow(
                        icon: "timer",
                        tint: Color(hex: "#8B5CF6"),
                        title: "交叉淡入淡出时长",
                        subtitle: "越长越柔和，越短越利落"
                    ) {
                        Menu {
                            ForEach([2, 4, 6, 8], id: \.self) { seconds in
                                Button {
                                    settings.settings.crossfadeSeconds = Double(seconds)
                                    Haptic.selection()
                                } label: {
                                    if Int(settings.settings.crossfadeSeconds) == seconds {
                                        Label("\(seconds) 秒", systemImage: "checkmark")
                                    } else {
                                        Text("\(seconds) 秒")
                                    }
                                }
                            }
                        } label: {
                            Text("\(Int(settings.settings.crossfadeSeconds)) 秒")
                                .font(LXFont.caption(12, weight: .semibold))
                                .foregroundStyle(settings.settings.accent.primary)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 7)
                                .background(Capsule().fill(settings.settings.accent.primary.opacity(0.14)))
                        }
                    }
                }

                divider

                SettingRow(
                    icon: "waveform.path.ecg",
                    tint: Color(hex: "#34D399"),
                    title: "音频可视化",
                    subtitle: "在播放器中显示动态频谱"
                ) {
                    Toggle("", isOn: $settings.settings.visualizerEnabled)
                        .labelsHidden()
                        .tint(settings.settings.accent.primary)
                        .accessibilityLabel("音频可视化")
                }

                divider

                SettingRow(
                    icon: "lock.iphone",
                    tint: Color(hex: "#F59E0B"),
                    title: "锁屏歌词",
                    subtitle: "在锁屏和系统播放界面显示当前歌词"
                ) {
                    Toggle("", isOn: $settings.settings.lockscreenLyricsEnabled)
                        .labelsHidden()
                        .tint(settings.settings.accent.primary)
                        .accessibilityLabel("锁屏歌词")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .lxGlass(radius: 26)
        }
    }

    // MARK: - Storage

    private var storageSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("存储")
            VStack(spacing: 0) {
                SettingRow(
                    icon: "photo.on.rectangle",
                    tint: Color(hex: "#38BDF8"),
                    title: "图片与网络缓存",
                    subtitle: "清理封面图片与接口响应缓存"
                ) {
                    Button {
                        Haptic.success()
                        app.clearImageCache()
                        cacheCleared = true
                    } label: {
                        Text(cacheCleared ? "已清理" : "清除")
                            .font(LXFont.caption(12, weight: .semibold))
                            .foregroundStyle(cacheCleared ? LXPalette.success : LXPalette.textPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Capsule().fill(.ultraThinMaterial))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                    .disabled(cacheCleared)
                }

                divider

                SettingRow(
                    icon: "arrow.down.circle.fill",
                    tint: Color(hex: "#38BDF8"),
                    title: "离线下载",
                    subtitle: "\(downloads.items.count) 首 · \(downloads.totalBytes.lxByteCount)"
                ) {
                    Button {
                        dismiss()
                        app.openLibrary(.downloads)
                    } label: {
                        Text("管理")
                            .font(LXFont.caption(12, weight: .semibold))
                            .foregroundStyle(LXPalette.textPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Capsule().fill(.ultraThinMaterial))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                }

                divider

                SettingRow(
                    icon: "folder.fill",
                    tint: Color(hex: "#38BDF8"),
                    title: "本地音乐",
                    subtitle: "在「音乐库 → 本地音乐」中导入和管理"
                ) {
                    Text("\(library.localTracks.count) 首")
                        .font(LXFont.caption(12, weight: .semibold))
                        .foregroundStyle(LXPalette.textSecondary)
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .lxGlass(radius: 26)
        }
    }

    // MARK: - Data

    private var dataSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("数据")
            VStack(spacing: 0) {
                Button {
                    Haptic.warning()
                    showResetConfirm = true
                } label: {
                    SettingRow(
                        icon: "trash.fill",
                        tint: LXPalette.danger,
                        title: "重置所有数据",
                        subtitle: "清空音源、歌单、收藏、记录、下载与本地音乐",
                        titleColor: LXPalette.danger
                    ) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(LXPalette.textTertiary)
                    }
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .lxGlass(radius: 26)
        }
    }

    // MARK: - About

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("关于")
            VStack(spacing: 0) {
                Button {
                    Haptic.light()
                    showGuide = true
                } label: {
                    SettingRow(
                        icon: "doc.text",
                        tint: Color(hex: "#8B5CF6"),
                        title: "音源配置格式",
                        subtitle: "线路、接口模板、字段映射与示例"
                    ) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(LXPalette.textTertiary)
                    }
                }
                .buttonStyle(.plain)

                divider

                Button {
                    Haptic.light()
                    showLegal = true
                } label: {
                    SettingRow(
                        icon: "checkmark.shield.fill",
                        tint: Color(hex: "#8B5CF6"),
                        title: "使用声明",
                        subtitle: "隐私、版权与第三方接口说明"
                    ) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(LXPalette.textTertiary)
                    }
                }
                .buttonStyle(.plain)

                divider

                Button {
                    Haptic.light()
                    versionCheckMessage = nil
                    Task { @MainActor in
                        await updates.checkForUpdate(force: true, interactive: true)
                        switch updates.lastCheckResult {
                        case .upToDate:
                            versionCheckMessage = "当前已是最新版本"
                        case .updateAvailable(let update):
                            versionCheckMessage = "发现新版本 \(update.version)，正在打开更新提示…"
                            try? await Task.sleep(nanoseconds: 650_000_000)
                            dismiss()
                        case .failed(let message):
                            versionCheckMessage = "检查更新失败：\(message)"
                        case .none:
                            break
                        }
                    }
                } label: {
                    SettingRow(
                        icon: "info.circle.fill",
                        tint: Color(hex: "#8B5CF6"),
                        title: "版本",
                        subtitle: "轻点检查新版本"
                    ) {
                        if updates.isChecking {
                            ProgressView()
                                .tint(LXPalette.textSecondary)
                                .scaleEffect(0.7)
                        } else {
                            Text(version)
                                .font(LXFont.caption(12, weight: .semibold))
                                .foregroundStyle(LXPalette.textSecondary)
                                .monospacedDigit()
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(updates.isChecking || updates.isDownloading)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .lxGlass(radius: 26)

            if let versionCheckMessage {
                Text(versionCheckMessage)
                    .font(LXFont.caption(11))
                    .foregroundStyle(LXPalette.textSecondary)
                    .padding(.horizontal, 8)
                    .transition(.opacity)
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 6) {
            Text("RoyM音乐 · 为 iOS 原生体验而设计")
                .font(LXFont.caption(11, weight: .semibold))
                .foregroundStyle(LXPalette.textSecondary)
            Text("SwiftUI · AVFoundation · MediaPlayer · 无第三方 SDK")
                .font(LXFont.caption(10))
                .foregroundStyle(LXPalette.textTertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 4)
    }

    // MARK: - Helpers

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(LXFont.title(18))
            .foregroundStyle(LXPalette.textPrimary)
            .padding(.leading, 4)
    }

    private func iconTile(_ systemName: String, tint: Color) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(tint.opacity(0.14))
                .frame(width: 36, height: 36)
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
        }
    }

    private var divider: some View {
        Divider()
            .overlay(LXPalette.divider)
            .padding(.leading, 48)
    }

    private func resetAll() {
        Haptic.warning()
        app.resetAllData()
        dismiss()
    }
}

private struct SettingRow<Trailing: View>: View {
    let icon: String
    let tint: Color
    let title: String
    var subtitle: String? = nil
    var titleColor: Color = LXPalette.textPrimary
    let trailing: () -> Trailing

    init(
        icon: String,
        tint: Color,
        title: String,
        subtitle: String? = nil,
        titleColor: Color = LXPalette.textPrimary,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.icon = icon
        self.tint = tint
        self.title = title
        self.subtitle = subtitle
        self.titleColor = titleColor
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(tint.opacity(0.14))
                    .frame(width: 36, height: 36)
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(LXFont.body(14, weight: .semibold))
                    .foregroundStyle(titleColor)
                if let subtitle {
                    Text(subtitle)
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.textSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            trailing()
        }
        .padding(.vertical, 9)
    }
}
