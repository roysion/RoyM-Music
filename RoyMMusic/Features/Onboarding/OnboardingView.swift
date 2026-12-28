import SwiftUI
import UIKit

/// Three-page first-run / re-viewable introduction to RoyM音乐:
/// 1. brand welcome, 2. features and source privacy, 3. playback gestures and lyrics.
///
/// Presented by `RootView` while `settings.onboardingCompleted == false`, and
/// re-presented from Settings via its own full-screen cover. The view never
/// writes settings itself; the presenter's `onComplete` closure decides whether
/// to mark onboarding complete (RootView) or just close the review (Settings).
struct OnboardingView: View {
    let isReview: Bool
    let onComplete: () -> Void

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool {
        systemReduceMotion || ProcessInfo.processInfo.arguments.contains("-uiTestsDisableAnimations")
    }
    @State private var page = 0

    private let pageCount = 3
    private let pageTitles = [
        String(localized: "欢迎"),
        String(localized: "功能与隐私"),
        String(localized: "手势与歌词")
    ]

    init(isReview: Bool = false, onComplete: @escaping () -> Void) {
        self.isReview = isReview
        self.onComplete = onComplete
    }

    var body: some View {
        ZStack {
            AuroraBackground()

            VStack(spacing: 0) {
                topBar
                TabView(selection: $page) {
                    welcomePage
                        .tag(0)
                    featuresPage
                        .tag(1)
                    gesturesPage
                        .tag(2)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                footer
            }
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled()
        .onChange(of: page) { _, newValue in
            announcePage(newValue)
        }
    }

    // MARK: - Chrome

    private var topBar: some View {
        HStack(spacing: 12) {
            RoyMBrandWordmark(glow: false)
                .frame(width: 66, height: 24)
                .accessibilityLabel("RoyM音乐")

            Spacer(minLength: 8)

            if isReview {
                Button {
                    finish()
                } label: {
                    Text("关闭")
                        .font(LXFont.caption(13, weight: .semibold))
                        .foregroundStyle(LXPalette.textSecondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(LXPalette.card.opacity(0.72)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭新手引导")
            } else if page < pageCount - 1 {
                Button {
                    finish()
                } label: {
                    Text("跳过")
                        .font(LXFont.caption(13, weight: .semibold))
                        .foregroundStyle(LXPalette.textSecondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(LXPalette.card.opacity(0.72)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("跳过新手引导")
                .accessibilityHint("跳过后可以在设置中重新查看")
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 8)
        .frame(minHeight: 46)
    }

    private var footer: some View {
        VStack(spacing: 16) {
            HStack(spacing: 7) {
                ForEach(0..<pageCount, id: \.self) { index in
                    Capsule()
                        .fill(index == page ? AnyShapeStyle(RoyMBrand.gradient) : AnyShapeStyle(Color.white.opacity(0.22)))
                        .frame(width: index == page ? 26 : 7, height: 7)
                }
            }
            .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.85), value: page)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("第 \(page + 1) 页，共 \(pageCount) 页")

            Button {
                Haptic.medium()
                advance()
            } label: {
                HStack(spacing: 8) {
                    Text(
                        page == pageCount - 1
                            ? String(localized: "开始使用")
                            : String(localized: "下一步")
                    )
                        .font(LXFont.body(16, weight: .semibold))
                    Image(systemName: page == pageCount - 1 ? "checkmark" : "arrow.right")
                        .font(.system(size: 13, weight: .bold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 54)
                .background(Capsule().fill(RoyMBrand.gradient))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.20), lineWidth: 0.8))
                .shadow(color: RoyMBrand.colors[1].opacity(0.35), radius: 18, x: 0, y: 9)
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel(
                page == pageCount - 1
                    ? String(localized: "开始使用")
                    : String(localized: "下一步，第 \(page + 2) 页，共 \(pageCount) 页")
            )
            .accessibilityHint(
                page == pageCount - 1
                    ? String(localized: "进入 RoyM音乐")
                    : String(localized: "查看下一页")
            )
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    // MARK: - Pages

    private var welcomePage: some View {
        ScrollView {
            VStack(spacing: 24) {
                Spacer(minLength: 22)

                ZStack {
                    RoundedRectangle(cornerRadius: 40, style: .continuous)
                        .fill(RoyMBrand.gradient)
                        .frame(width: 170, height: 170)
                        .blur(radius: 38)
                        .opacity(0.34)
                    Image("BrandMark")
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: 142, height: 142)
                        .clipShape(RoundedRectangle(cornerRadius: 34, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 34, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                        }
                        .shadow(color: Color.black.opacity(0.45), radius: 24, x: 0, y: 14)
                }
                .accessibilityHidden(true)

                VStack(spacing: 10) {
                    Text("RoyM音乐")
                        .font(LXFont.display(38))
                        .foregroundStyle(LXPalette.textPrimary)
                    Text("把喜欢的音乐，留在身边")
                        .font(LXFont.title(20))
                        .foregroundStyle(LXPalette.textPrimary.opacity(0.92))
                    Text("原生 SwiftUI 打造的个人音乐播放器。多音源聚合、离线下载、歌词与 Live Activity，全都装进一台只属于你的随身曲库。")
                        .font(LXFont.body(14))
                        .foregroundStyle(LXPalette.textSecondary)
                        .multilineTextAlignment(.center)
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 6)
                }
                .accessibilityElement(children: .combine)

                HStack(spacing: 8) {
                    CapsuleTag(text: "无广告", icon: "checkmark", tint: LXPalette.success)
                    CapsuleTag(text: "无账号", icon: "person.crop.circle", tint: LXPalette.success)
                    CapsuleTag(text: "本地存储", icon: "internaldrive", tint: LXPalette.success)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("无广告、无账号、数据本地存储")

                Spacer(minLength: 22)
            }
            .padding(.horizontal, 26)
        }
        .scrollIndicators(.hidden)
    }

    private var featuresPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                pageHeading(
                    title: "你的音乐，由你掌控",
                    subtitle: "一个播放器，连接你信任的音源。"
                )

                VStack(spacing: 0) {
                    OnboardingFeatureRow(
                        icon: "antenna.radiowaves.left.and.right",
                        tint: Color(hex: "#38BDF8"),
                        title: "多音源聚合",
                        detail: "JSON 音源、洛雪 JS 自定义源与 MusicFree 插件统一搜索，自动测速选路，失败时切换备用线路。"
                    )
                    onboardingDivider
                    OnboardingFeatureRow(
                        icon: "arrow.down.circle.fill",
                        tint: Color(hex: "#34D399"),
                        title: "离线下载",
                        detail: "把想听的歌下载到本机，支持仅 Wi-Fi、后台下载与完成通知，可以在设置里随时调整。"
                    )
                    onboardingDivider
                    OnboardingFeatureRow(
                        icon: "quote.bubble.fill",
                        tint: Color(hex: "#A78BFA"),
                        title: "歌词与翻译",
                        detail: "双语歌词、封面歌词浮层，以及锁屏和灵动岛的实时歌词。"
                    )
                    onboardingDivider
                    OnboardingFeatureRow(
                        icon: "internaldrive.fill",
                        tint: Color(hex: "#F59E0B"),
                        title: "本地曲库",
                        detail: "导入本地音频与歌单，离线收藏、最近播放与下载统一管理。"
                    )
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
                .lxGlass(radius: 26)

                OnboardingPrivacyCard()

                Spacer(minLength: 18)
            }
            .padding(.horizontal, 22)
            .padding(.top, 4)
        }
        .scrollIndicators(.hidden)
    }

    private var gesturesPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                pageHeading(
                    title: "手势、歌词与播放",
                    subtitle: "轻点、滑动，把播放页变成你的舞台。"
                )

                OnboardingLyricsPreview()

                VStack(spacing: 0) {
                    OnboardingGestureRow(
                        icon: "arrow.left",
                        title: "边缘右滑返回",
                        detail: "从屏幕左缘向右滑动，收起正在播放页"
                    )
                    onboardingDivider
                    OnboardingGestureRow(
                        icon: "arrow.up.arrow.down",
                        title: "上下滑动切歌",
                        detail: "在播放页纵向滑动，切换上一首 / 下一首"
                    )
                    onboardingDivider
                    OnboardingGestureRow(
                        icon: "chevron.down",
                        title: "下滑收起播放器",
                        detail: "向下拖动完整播放页，回到音乐库"
                    )
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
                .lxGlass(radius: 26)

                Text("以上手势都可以在「设置 → 播放器手势」中单独开关；歌词、音质与下载策略也在设置中。")
                    .font(LXFont.caption(11))
                    .foregroundStyle(LXPalette.textTertiary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)

                Spacer(minLength: 18)
            }
            .padding(.horizontal, 22)
            .padding(.top, 4)
        }
        .scrollIndicators(.hidden)
    }

    private func pageHeading(title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(AppLocalization.string(title))
                .font(LXFont.display(28))
                .foregroundStyle(LXPalette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text(AppLocalization.string(subtitle))
                .font(LXFont.body(14))
                .foregroundStyle(LXPalette.textSecondary)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Actions

    private func advance() {
        guard page < pageCount - 1 else {
            finish()
            return
        }
        if reduceMotion {
            page += 1
        } else {
            withAnimation(.easeInOut(duration: 0.28)) {
                page += 1
            }
        }
    }

    private func finish() {
        Haptic.success()
        onComplete()
    }

    private func announcePage(_ index: Int) {
        guard UIAccessibility.isVoiceOverRunning, pageTitles.indices.contains(index) else { return }
        UIAccessibility.post(
            notification: .announcement,
            argument: String(
                localized: "第 \(index + 1) 页，共 \(pageCount) 页：\(pageTitles[index])"
            )
        )
    }

    private var onboardingDivider: some View {
        Divider()
            .overlay(LXPalette.divider)
            .padding(.leading, 48)
    }
}

// MARK: - Building blocks

private struct OnboardingFeatureRow: View {
    let icon: String
    let tint: Color
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(tint.opacity(0.15))
                    .frame(width: 36, height: 36)
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(AppLocalization.string(title))
                    .font(LXFont.body(15, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)
                Text(AppLocalization.string(detail))
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}

private struct OnboardingGestureRow: View {
    let icon: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(RoyMBrand.colors[1].opacity(0.16))
                    .frame(width: 36, height: 36)
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(RoyMBrand.colors[1])
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(AppLocalization.string(title))
                    .font(LXFont.body(15, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)
                Text(AppLocalization.string(detail))
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}

private struct OnboardingPrivacyCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(LXPalette.success.opacity(0.16))
                        .frame(width: 36, height: 36)
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(LXPalette.success)
                }
                .accessibilityHidden(true)

                Text("音源与隐私")
                    .font(LXFont.body(15, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)

                Spacer(minLength: 6)

                CapsuleTag(text: "仅存本机", icon: "iphone", tint: LXPalette.success)
            }

            Text("音源配置、歌单、收藏、播放记录与下载文件只保存在这台设备上；应用没有账号系统，也不会上传你的音乐数据。搜索与在线歌词请求会直接发往你配置的音源和歌词服务。")
                .font(LXFont.caption(12))
                .foregroundStyle(LXPalette.textSecondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .lxGlass(radius: 24)
        .accessibilityElement(children: .combine)
    }
}

/// Decorative lyric card that previews the current-line / translation layout.
private struct OnboardingLyricsPreview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image("BrandMark")
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 32, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text("正在播放")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.55))
                    Text("歌词与翻译预览")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.92))
                }

                Spacer(minLength: 6)

                Image(systemName: "waveform")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(RoyMBrand.colors[0])
            }

            Text("晚风把城市吹成一片海")
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.8)

            Text("The evening breeze turns the city into a sea")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.55))
                .lineLimit(2)

            Text("下一句歌词在这里，跟着旋律继续向前")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.30))
                .lineLimit(1)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(hex: "#18233D"), Color(hex: "#0A0C16")],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        }
        .overlay {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.8)
        }
        .shadow(color: Color.black.opacity(0.22), radius: 20, x: 0, y: 12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("歌词显示预览：原文、翻译与下一句歌词")
    }
}
