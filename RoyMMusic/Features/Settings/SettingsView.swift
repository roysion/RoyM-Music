import SwiftUI
import Foundation

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var updates: UpdateManager

    @State private var showResetConfirm = false
    @State private var showGuide = false
    @State private var showLegal = false
    @State private var cacheCleared = false
    @State private var versionCheckMessage: String?
    @State private var showWorkbench = false
    @State private var showSavePresetAlert = false
    @State private var presetName = ""
    @State private var showOnboarding = false
    @State private var showLanguageRestart = false

    private var version: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.2.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    private var reduceMotion: Bool {
        systemReduceMotion || ProcessInfo.processInfo.arguments.contains("-uiTestsDisableAnimations")
    }

    var body: some View {
        ZStack {
            AuroraBackground()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    topBar
                    banner
                    playbackSection
                    gestureSection
                    appearanceSection
                    languageSection
                    lyricsSection
                    audioSection
                    storageSection
                    downloadsSection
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
        .fullScreenCover(isPresented: $showOnboarding) {
            OnboardingView(isReview: true) {
                settings.settings.onboardingCompleted = true
                showOnboarding = false
            }
            .environmentObject(settings)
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
        .alert("保存自定义预设", isPresented: $showSavePresetAlert) {
            TextField("预设名称", text: $presetName)
            Button("保存") {
                saveWorkbenchPreset()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将当前调音台参数保存为预设，之后可在「自定义预设」中一键应用。")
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
                Image("BrandMark")
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 62, height: 62)
                    .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                    }
                    .shadow(color: Color.black.opacity(0.35), radius: 12, x: 0, y: 6)
                    .accessibilityLabel("RoyM音乐")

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

    // MARK: - Player gestures

    private var gestureSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("播放器手势")
            VStack(spacing: 0) {
                SettingRow(
                    icon: "arrow.left",
                    tint: Color(hex: "#F59E0B"),
                    title: "边缘右滑返回",
                    subtitle: "从屏幕左缘向右滑动，收起正在播放页"
                ) {
                    Toggle("", isOn: $settings.settings.playerEdgeSwipeBackEnabled)
                        .labelsHidden()
                        .tint(settings.settings.accent.primary)
                        .accessibilityLabel("边缘右滑返回")
                }

                divider

                SettingRow(
                    icon: "arrow.up.arrow.down",
                    tint: Color(hex: "#F59E0B"),
                    title: "上下滑动切歌",
                    subtitle: "在播放页纵向滑动，切换上一首或下一首"
                ) {
                    Toggle("", isOn: $settings.settings.playerVerticalSwipeEnabled)
                        .labelsHidden()
                        .tint(settings.settings.accent.primary)
                        .accessibilityLabel("上下滑动切歌")
                }

                divider

                SettingRow(
                    icon: "chevron.down",
                    tint: Color(hex: "#F59E0B"),
                    title: "下滑收起播放器",
                    subtitle: "在播放页向下拖动，收起完整播放器"
                ) {
                    Toggle("", isOn: $settings.settings.playerSwipeDownToDismissEnabled)
                        .labelsHidden()
                        .tint(settings.settings.accent.primary)
                        .accessibilityLabel("下滑收起播放器")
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
            settings.settings.accent = theme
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
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: selected)
        }
        .buttonStyle(PressableButtonStyle(scale: 0.92))
        .accessibilityLabel("主题色 \(theme.title)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - Language

    private var languageSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("语言")
            VStack(spacing: 0) {
                SettingRow(
                    icon: "globe",
                    tint: Color(hex: "#38BDF8"),
                    title: "应用语言",
                    subtitle: "跟随系统或指定语言，重启应用后生效"
                ) {
                    Menu {
                        ForEach(AppLanguage.allCases) { language in
                            Button {
                                chooseLanguage(language)
                            } label: {
                                if settings.settings.language == language {
                                    Label(language.title, systemImage: "checkmark")
                                } else {
                                    Text(language.title)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(settings.settings.language.title)
                                .font(LXFont.caption(12, weight: .semibold))
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(LXPalette.textTertiary)
                        }
                        .foregroundStyle(settings.settings.accent.primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(settings.settings.accent.primary.opacity(0.10)))
                    }
                    .accessibilityLabel("应用语言")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .lxGlass(radius: 26)
        }
        .alert("需要重新启动应用", isPresented: $showLanguageRestart) {
            Button("好", role: .cancel) {}
        } message: {
            Text("语言设置已保存，退出并重新打开 RoyM音乐后生效。")
        }
    }

    private func chooseLanguage(_ language: AppLanguage) {
        guard settings.settings.language != language else { return }
        Haptic.selection()
        settings.setLanguage(language)
        // Present after the menu's dismissal animation has started.
        DispatchQueue.main.async {
            showLanguageRestart = true
        }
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
                    icon: "text.append",
                    tint: Color(hex: "#38BDF8"),
                    title: "封面歌词翻译",
                    subtitle: "在封面浮层中同时显示当前句的翻译"
                ) {
                    Toggle("", isOn: $settings.settings.showTranslationInPreview)
                        .labelsHidden()
                        .tint(settings.settings.accent.primary)
                        .accessibilityLabel("封面歌词翻译")
                }

                divider

                SettingRow(
                    icon: "text.alignleft",
                    tint: Color(hex: "#38BDF8"),
                    title: "封面歌词行数",
                    subtitle: "两行交替或三行显示"
                ) {
                    Menu {
                        ForEach([2, 3], id: \.self) { count in
                            Button {
                                settings.settings.coverLyricsLineCount = count
                                Haptic.selection()
                            } label: {
                                if settings.settings.coverLyricsLineCount == count {
                                    Label("\(count) 行", systemImage: "checkmark")
                                } else {
                                    Text("\(count) 行")
                                }
                            }
                        }
                    } label: {
                        Text("\(settings.settings.coverLyricsLineCount) 行")
                            .font(LXFont.caption(12, weight: .semibold))
                            .foregroundStyle(settings.settings.accent.primary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(Capsule().fill(settings.settings.accent.primary.opacity(0.14)))
                    }
                    .accessibilityLabel("封面歌词行数")
                }

                divider

                SettingRow(
                    icon: "timer",
                    tint: Color(hex: "#38BDF8"),
                    title: "歌词偏移",
                    subtitle: "正值提前，负值延后（-10 到 10 秒）"
                ) {
                    HStack(spacing: 8) {
                        Slider(
                            value: $settings.settings.lyricsOffset,
                            in: -10...10,
                            step: 0.1
                        )
                        .frame(width: 106)
                        .tint(settings.settings.accent.primary)
                        .accessibilityLabel("歌词偏移")

                        Text(String(format: "%+.1fs", settings.settings.lyricsOffset))
                            .font(LXFont.caption(11, weight: .semibold))
                            .foregroundStyle(LXPalette.textSecondary)
                            .monospacedDigit()
                            .frame(width: 40, alignment: .trailing)
                    }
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
                    subtitle: "均衡器、低音、人声、现场、3D 环绕与自定义调音台"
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

            audioWorkbenchCard
        }
    }

    // MARK: - Audio workbench

    private var audioWorkbenchCard: some View {
        VStack(spacing: 0) {
            Button {
                Haptic.light()
                showWorkbench.toggle()
            } label: {
                SettingRow(
                    icon: "slider.vertical.3",
                    tint: settings.settings.accent.primary,
                    title: "自定义调音台",
                    subtitle: workbenchHeaderSubtitle
                ) {
                    HStack(spacing: 8) {
                        if settings.settings.audioEffect == .custom {
                            Circle()
                                .fill(LXPalette.success)
                                .frame(width: 7, height: 7)
                                .accessibilityHidden(true)
                        }
                        Image(systemName: "chevron.down")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(LXPalette.textTertiary)
                            .rotationEffect(.degrees(showWorkbench ? 180 : 0))
                            .animation(
                                reduceMotion ? nil : .easeInOut(duration: 0.22),
                                value: showWorkbench
                            )
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("自定义调音台")
            .accessibilityValue(
                showWorkbench ? String(localized: "已展开") : String(localized: "已折叠")
            )
            .accessibilityHint(
                showWorkbench ? String(localized: "轻点收起") : String(localized: "轻点展开")
            )

            if showWorkbench {
                divider
                workbenchControls
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .lxGlass(radius: 26)
    }

    private var workbenchHeaderSubtitle: String {
        if settings.settings.audioWorkbenchBypassed {
            return String(localized: "A/B 正在试听原声 · 绕过全部音效")
        }
        if settings.settings.audioEffect == .custom {
            return String(localized: "自定义音效已启用 · 5 段均衡、前级、混响与 3D 环绕")
        }
        return String(localized: "5 段均衡、前级、混响与 3D 环绕 · 可存预设与设备档案")
    }

    private var workbenchControls: some View {
        VStack(spacing: 0) {
            SettingRow(
                icon: "waveform.badge.plus",
                tint: settings.settings.accent.primary,
                title: "启用自定义音效",
                subtitle: "开启后使用下方参数并覆盖上方固定预设；关闭则回到原声"
            ) {
                Toggle("", isOn: customWorkbenchBinding)
                    .labelsHidden()
                    .tint(settings.settings.accent.primary)
                    .accessibilityLabel("启用自定义音效")
            }

            divider

            SettingRow(
                icon: "arrow.left.arrow.right.circle.fill",
                tint: Color(hex: "#F59E0B"),
                title: "A/B 原声对比",
                subtitle: "临时绕过全部音效；音量均衡与限幅仍生效"
            ) {
                Toggle("", isOn: $settings.settings.audioWorkbenchBypassed)
                    .labelsHidden()
                    .tint(settings.settings.accent.primary)
                    .accessibilityLabel("A/B 原声对比")
            }

            divider

            outputProfileRow

            divider

            customPresetRow

            divider

            workbenchSliders
        }
    }

    private var customWorkbenchBinding: Binding<Bool> {
        Binding(
            get: { settings.settings.audioEffect == .custom },
            set: { enabled in
                settings.settings.audioEffect = enabled ? .custom : .off
                Haptic.selection()
            }
        )
    }

    private var outputProfileRow: some View {
        let active = settings.settings.audioWorkbenchActiveProfile
        let saved = settings.settings.audioWorkbenchProfiles[active.rawValue] != nil
        let savedText = saved
            ? String(localized: " · 已保存")
            : String(localized: " · 未单独保存")
        return SettingRow(
            icon: active.iconName,
            tint: Color(hex: "#38BDF8"),
            title: "输出设备档案",
            subtitle: String(localized: "当前：\(active.title)\(savedText)")
        ) {
            Menu {
                Section("保存") {
                    Button {
                        settings.settings.saveAudioWorkbenchProfile()
                        Haptic.success()
                    } label: {
                        Label("保存当前参数到「\(active.title)」", systemImage: "square.and.arrow.down")
                    }
                }
                Section("选择档案") {
                    ForEach(AudioOutputProfileKey.allCases) { key in
                        Button {
                            settings.settings.activateAudioWorkbenchProfile(key)
                            Haptic.selection()
                        } label: {
                            if key == active {
                                Label(key.title, systemImage: "checkmark")
                            } else {
                                Label(key.title, systemImage: key.iconName)
                            }
                        }
                    }
                }
                if saved {
                    Section {
                        Button(role: .destructive) {
                            settings.settings.deleteAudioWorkbenchProfile(for: active)
                            Haptic.warning()
                        } label: {
                            Label("删除「\(active.title)」档案", systemImage: "trash")
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(active.title)
                        .font(LXFont.caption(12, weight: .semibold))
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(LXPalette.textTertiary)
                }
                .foregroundStyle(settings.settings.accent.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Capsule().fill(settings.settings.accent.primary.opacity(0.10)))
            }
            .accessibilityLabel("选择输出设备档案，当前\(active.title)")
        }
    }

    private var sortedCustomPresets: [AudioCustomPreset] {
        settings.settings.audioEffectCustomPresets.sorted { $0.createdAt > $1.createdAt }
    }

    private var customPresetRow: some View {
        let presets = sortedCustomPresets
        return SettingRow(
            icon: "square.stack.3d.up.fill",
            tint: Color(hex: "#8B5CF6"),
            title: "自定义预设",
            subtitle: presets.isEmpty
                ? String(localized: "把当前调音台参数保存下来，随时一键应用")
                : String(localized: "\(presets.count) 个已保存预设，可应用或删除")
        ) {
            Menu {
                if !presets.isEmpty {
                    Section("应用") {
                        ForEach(presets) { preset in
                            Button {
                                settings.settings.applyAudioWorkbenchPreset(id: preset.id)
                                Haptic.selection()
                            } label: {
                                if preset.values == settings.settings.audioWorkbenchValues.normalized {
                                    Label(preset.name, systemImage: "checkmark")
                                } else {
                                    Text(preset.name)
                                }
                            }
                        }
                    }
                    Section("删除") {
                        ForEach(presets) { preset in
                            Button(role: .destructive) {
                                settings.settings.deleteAudioWorkbenchPreset(id: preset.id)
                                Haptic.warning()
                            } label: {
                                Label(preset.name, systemImage: "trash")
                            }
                        }
                    }
                }
                Section {
                    Button {
                        beginSavePreset()
                    } label: {
                        Label("保存当前设置…", systemImage: "plus")
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 10, weight: .bold))
                    Text("管理")
                        .font(LXFont.caption(12, weight: .semibold))
                }
                .foregroundStyle(settings.settings.accent.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Capsule().fill(settings.settings.accent.primary.opacity(0.10)))
            }
            .accessibilityLabel("管理自定义预设")
        }
    }

    private var workbenchSliders: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("5 段均衡")
                    .font(LXFont.caption(11, weight: .semibold))
                    .foregroundStyle(LXPalette.textSecondary)
                Spacer()
                Button {
                    settings.settings.resetAudioWorkbenchValues()
                    Haptic.light()
                } label: {
                    Text("重置参数")
                        .font(LXFont.caption(10, weight: .semibold))
                        .foregroundStyle(LXPalette.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(LXPalette.card.opacity(0.72)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.8))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("重置调音台参数")
            }

            ForEach(0..<AudioWorkbenchValues.bandCount, id: \.self) { index in
                WorkbenchSliderRow(
                    title: AudioWorkbenchValues.bandTitles[index],
                    value: workbenchBandBinding(index),
                    range: AudioWorkbenchValues.gainRange,
                    step: 0.5,
                    style: .decibels,
                    tint: settings.settings.accent.primary,
                    accessibilityLabel: String(
                        localized: "均衡器 \(AudioWorkbenchValues.bandAccessibilityTitles[index])"
                    )
                )
            }

            Divider()
                .overlay(LXPalette.divider)
                .padding(.vertical, 1)

            WorkbenchSliderRow(
                title: "前级",
                value: workbenchBinding(\.preamp),
                range: AudioWorkbenchValues.preampRange,
                step: 0.5,
                style: .decibels,
                tint: settings.settings.accent.primary,
                accessibilityLabel: "前级增益"
            )
            WorkbenchSliderRow(
                title: "混响",
                value: workbenchBinding(\.reverbMix),
                range: AudioWorkbenchValues.reverbRange,
                step: 0.01,
                style: .percent,
                tint: settings.settings.accent.primary,
                accessibilityLabel: "混响比例"
            )
            WorkbenchSliderRow(
                title: "3D 环绕",
                value: workbenchBinding(\.surroundMix),
                range: AudioWorkbenchValues.surroundRange,
                step: 0.01,
                style: .percent,
                tint: settings.settings.accent.primary,
                accessibilityLabel: "3D 环绕比例"
            )

            Text("自定义音效开启时生效；A/B 会绕过全部音效。上方「音效强度」会缩放这里的均衡增益与混响/环绕比例，前级不受强度影响。")
                .font(LXFont.caption(10.5))
                .foregroundStyle(LXPalette.textTertiary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        }
        .padding(.vertical, 12)
    }

    private func workbenchBandBinding(_ index: Int) -> Binding<Double> {
        Binding(
            get: {
                let gains = settings.settings.audioWorkbenchValues.gains
                return gains.indices.contains(index) ? gains[index] : 0
            },
            set: { newValue in
                var values = settings.settings.audioWorkbenchValues
                values.setGain(newValue, at: index)
                settings.settings.audioWorkbenchValues = values.normalized
            }
        )
    }

    private func workbenchBinding(
        _ keyPath: WritableKeyPath<AudioWorkbenchValues, Double>
    ) -> Binding<Double> {
        Binding(
            get: { settings.settings.audioWorkbenchValues[keyPath: keyPath] },
            set: { newValue in
                var values = settings.settings.audioWorkbenchValues
                values[keyPath: keyPath] = newValue
                settings.settings.audioWorkbenchValues = values.normalized
            }
        )
    }

    private func beginSavePreset() {
        presetName = String(localized: "我的预设 \(settings.settings.audioEffectCustomPresets.count + 1)")
        DispatchQueue.main.async {
            showSavePresetAlert = true
        }
    }

    private func saveWorkbenchPreset() {
        let saved = settings.settings.saveAudioWorkbenchPreset(named: presetName)
        presetName = saved.name
        Haptic.success()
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
                        Text(
                            cacheCleared
                                ? String(localized: "已清理")
                                : String(localized: "清除")
                        )
                            .font(LXFont.caption(12, weight: .semibold))
                            .foregroundStyle(cacheCleared ? LXPalette.success : LXPalette.textPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Capsule().fill(LXPalette.card.opacity(0.72)))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                    .disabled(cacheCleared)
                }

                divider

                DownloadStorageRow {
                    dismiss()
                    app.openLibrary(.downloads)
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

    // MARK: - Downloads

    private var downloadsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("下载")
            VStack(spacing: 0) {
                SettingRow(
                    icon: "arrow.down.to.line",
                    tint: Color(hex: "#34D399"),
                    title: "后台下载",
                    subtitle: "离开应用后继续下载队列，返回时可接着查看进度"
                ) {
                    Toggle("", isOn: $settings.settings.backgroundDownloadsEnabled)
                        .labelsHidden()
                        .tint(settings.settings.accent.primary)
                        .accessibilityLabel("后台下载")
                }

                divider

                SettingRow(
                    icon: "wifi",
                    tint: Color(hex: "#34D399"),
                    title: "仅 Wi-Fi 下载",
                    subtitle: "使用蜂窝网络时暂停下载，避免消耗流量"
                ) {
                    Toggle("", isOn: $settings.settings.downloadsWiFiOnly)
                        .labelsHidden()
                        .tint(settings.settings.accent.primary)
                        .accessibilityLabel("仅 Wi-Fi 下载")
                }

                divider

                SettingRow(
                    icon: "battery.50",
                    tint: Color(hex: "#34D399"),
                    title: "低电量暂停下载",
                    subtitle: "设备进入低电量模式时暂停新下载，退出后自动恢复"
                ) {
                    Toggle("", isOn: $settings.settings.downloadsPauseInLowPowerMode)
                        .labelsHidden()
                        .tint(settings.settings.accent.primary)
                        .accessibilityLabel("低电量暂停下载")
                }

                divider

                SettingRow(
                    icon: "bell.badge.fill",
                    tint: Color(hex: "#34D399"),
                    title: "下载完成通知",
                    subtitle: "离线下载完成后发送本地通知"
                ) {
                    Toggle("", isOn: $settings.settings.downloadNotificationsEnabled)
                        .labelsHidden()
                        .tint(settings.settings.accent.primary)
                        .accessibilityLabel("下载完成通知")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .lxGlass(radius: 26)

            Text("后台下载与完成通知受系统授权与网络状态影响，修改后对新下载任务生效。")
                .font(LXFont.caption(10.5))
                .foregroundStyle(LXPalette.textTertiary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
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
                    showOnboarding = true
                } label: {
                    SettingRow(
                        icon: "sparkles",
                        tint: Color(hex: "#8B5CF6"),
                        title: "重新查看新手引导",
                        subtitle: "品牌介绍、音源隐私与播放手势速览"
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
                            versionCheckMessage = String(localized: "当前已是最新版本")
                        case .updateAvailable(let update):
                            versionCheckMessage = String(
                                localized: "发现新版本 \(update.version)，正在打开更新提示…"
                            )
                            try? await Task.sleep(nanoseconds: 650_000_000)
                            dismiss()
                        case .failed(let message):
                            versionCheckMessage = String(localized: "检查更新失败：\(message)")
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
        Text(AppLocalization.string(title))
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

/// The only settings row that depends on `DownloadManager`. Keeping it in a
/// leaf view means transfer-progress ticks invalidate just this row instead of
/// the entire settings scroll body.
private struct DownloadStorageRow: View {
    @EnvironmentObject private var downloads: DownloadManager
    let onManage: () -> Void

    var body: some View {
        SettingRow(
            icon: "arrow.down.circle.fill",
            tint: Color(hex: "#38BDF8"),
            title: "离线下载",
            subtitle: String(
                localized: "\(downloads.items.count) 首 · \(downloads.totalBytes.lxByteCount)"
            )
        ) {
            Button(action: onManage) {
                Text("管理")
                    .font(LXFont.caption(12, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(LXPalette.card.opacity(0.72)))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 0.8))
            }
            .buttonStyle(.plain)
        }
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
                Text(AppLocalization.string(title))
                    .font(LXFont.body(14, weight: .semibold))
                    .foregroundStyle(titleColor)
                if let subtitle {
                    Text(AppLocalization.string(subtitle))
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

private enum WorkbenchValueStyle {
    case decibels
    case percent
}

/// Compact labelled slider used inside the audio workbench card.
private struct WorkbenchSliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let style: WorkbenchValueStyle
    let tint: Color
    let accessibilityLabel: String

    private var valueText: String {
        switch style {
        case .decibels:
            if abs(value) < 0.05 { return "0.0 dB" }
            return String(format: "%+.1f dB", value)
        case .percent:
            return String(format: "%.0f%%", value * 100)
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(AppLocalization.string(title))
                .font(LXFont.caption(11, weight: .semibold))
                .foregroundStyle(LXPalette.textSecondary)
                .frame(width: 52, alignment: .leading)

            Slider(value: $value, in: range, step: step)
                .tint(tint)
                .accessibilityLabel(Text(AppLocalization.string(accessibilityLabel)))
                .accessibilityValue(valueText)

            Text(valueText)
                .font(LXFont.caption(10.5, weight: .semibold))
                .foregroundStyle(LXPalette.textSecondary)
                .monospacedDigit()
                .frame(width: 52, alignment: .trailing)
        }
    }
}
