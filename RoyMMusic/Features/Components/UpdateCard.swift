import SwiftUI
import Foundation

struct UpdateCard: View {
    let update: AppUpdate

    @Environment(\.openURL) private var openURL
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var updates: UpdateManager

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            header

            if let error = updates.downloadError {
                Label(AppLocalization.string(error), systemImage: "exclamationmark.triangle.fill")
                    .font(LXFont.caption(11, weight: .medium))
                    .foregroundStyle(LXPalette.danger)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if updates.isDownloading {
                progressRow
            }

            actionRow
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lxGlass(radius: 30)
        .padding(.horizontal, 14)
        .accessibilityElement(children: .contain)
    }

    private var progressRow: some View {
        let progress = min(max(updates.downloadProgress, 0), 1)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text("正在下载新版 IPA")
                    .font(LXFont.caption(11, weight: .semibold))
                    .foregroundStyle(LXPalette.textSecondary)
                Spacer()
                Text("\(Int((progress * 100).rounded()))%")
                    .font(LXFont.caption(11, weight: .bold))
                    .foregroundStyle(settings.settings.accent.primary)
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }

            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(LXPalette.textTertiary.opacity(0.18))
                    Capsule()
                        .fill(settings.settings.accent.gradient)
                        .frame(width: proxy.size.width * progress)
                }
            }
            .frame(height: 6)
            .animation(.easeOut(duration: 0.18), value: progress)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("正在下载新版 IPA \(Int((progress * 100).rounded()))%")
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle()
                    .fill(settings.settings.accent.gradient)
                Image(systemName: "sparkles")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .shadow(color: Color.black.opacity(0.16), radius: 3, x: 0, y: 2)
            }
            .frame(width: 42, height: 42)
            .shadow(color: settings.settings.accent.primary.opacity(0.28), radius: 12, x: 0, y: 6)

            VStack(alignment: .leading, spacing: 3) {
                Text("发现新版本")
                    .font(LXFont.caption(11, weight: .bold))
                    .foregroundStyle(settings.settings.accent.primary)
                    .textCase(.uppercase)
                Text("v\(update.version)")
                    .font(LXFont.title(19))
                    .foregroundStyle(LXPalette.textPrimary)
                Text(subtitle)
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)

            Menu {
                Button {
                    openURL(update.releasePageURL)
                } label: {
                    Label("查看更新说明", systemImage: "doc.text")
                }
                Button {
                    Haptic.light()
                    updates.ignoreCurrentVersion()
                } label: {
                    Label("忽略此版本", systemImage: "eye.slash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(LXPalette.textSecondary)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(LXPalette.card.opacity(0.72)))
                    .overlay {
                        Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
                    }
            }
            .buttonStyle(.plain)
            .disabled(updates.isDownloading)
            .opacity(updates.isDownloading ? 0.45 : 1)
            .accessibilityLabel("更新选项")
        }
    }

    private var actionRow: some View {
        HStack(spacing: 10) {
            Button {
                Haptic.light()
                updates.dismissPrompt()
            } label: {
                Text("稍后")
                    .font(LXFont.body(14, weight: .semibold))
                    .foregroundStyle(LXPalette.textSecondary)
                    .padding(.horizontal, 17)
                    .frame(height: 46)
                    .background {
                        Capsule().fill(LXPalette.textSecondary.opacity(0.10))
                    }
                    .overlay {
                        Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.8)
                    }
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(updates.isDownloading)
            .opacity(updates.isDownloading ? 0.45 : 1)

            Spacer(minLength: 0)

            Button {
                Haptic.light()
                Task { await updates.downloadAndShareLatestIPA() }
            } label: {
                HStack(spacing: 7) {
                    if updates.isDownloading {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .controlSize(.small)
                            .tint(.white)
                    } else {
                        Image(systemName: "arrow.down.to.line")
                            .font(.system(size: 12, weight: .bold))
                    }
                    Text(
                        updates.isDownloading
                            ? String(localized: "正在下载…")
                            : String(localized: "下载新版 IPA")
                    )
                        .font(LXFont.body(14, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 18)
                .frame(height: 46)
                .background {
                    Capsule().fill(settings.settings.accent.gradient)
                }
                .overlay {
                    Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
                }
                .shadow(
                    color: settings.settings.accent.primary.opacity(0.30),
                    radius: 12,
                    x: 0,
                    y: 6
                )
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(updates.isDownloading)
            .opacity(updates.isDownloading ? 0.82 : 1)
        }
    }

    private var subtitle: String {
        if update.ipaSize > 0 {
            let size = ByteCountFormatter.string(
                fromByteCount: update.ipaSize,
                countStyle: .file
            )
            return String(
                localized: "新版 IPA 约 \(size)，下载完成后自动打开分享菜单，可选择签名工具安装。"
            )
        }
        return String(localized: "下载最新 IPA 后自动打开分享菜单，可选择签名工具安装。")
    }
}
