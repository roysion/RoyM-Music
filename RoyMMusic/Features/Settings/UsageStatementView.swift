import SwiftUI

struct UsageStatementView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        introCard
                        section(
                            title: "隐私与数据",
                            icon: "lock.shield.fill",
                            paragraphs: [
                                "RoyM音乐不收集、不上传任何个人信息，也不包含账号、广告或数据统计 SDK。",
                                "收藏、歌单、播放记录、音源配置、下载文件与本地导入的音乐只保存在当前设备。删除应用会同时删除这些数据。",
                                "网络请求只会在搜索、播放、下载、测速与获取歌词时发送到你添加的音源地址。应用启动或回到前台时还会匿名访问 GitHub 的公开 Releases 接口检查新版本，下载更新时访问对应的 GitHub 发布资源；这些更新请求不会上传设备标识、播放记录或任何个人信息。内置示例音源完全离线。"
                            ]
                        )
                        section(
                            title: "音源与版权",
                            icon: "antenna.radiowaves.left.and.right",
                            paragraphs: [
                                "应用不内置任何第三方音乐接口、音乐平台账号或受版权保护的内容。线上音源由使用者自行导入、配置并启用。",
                                "请仅接入你有权访问的服务，并遵守服务条款、当地法律与版权规定。不要使用本应用获取或传播未经授权的内容。",
                                "第三方音源的可用性、内容与合法性由使用者自行判断，应用无法保证其持续可用。"
                            ]
                        )
                        section(
                            title: "内置示例内容",
                            icon: "sparkles",
                            paragraphs: [
                                "内置的 8 首示例曲目、歌词、封面与应用图标均为原创合成内容，仅用于演示界面和功能，可离线使用。",
                                "示例曲目、艺人和专辑名称均为虚构，不代表任何真实艺人、唱片公司或版权方。"
                            ]
                        )
                        section(
                            title: "第三方组件",
                            icon: "shippingbox.fill",
                            paragraphs: [
                                "应用仅使用 Apple 系统框架（SwiftUI、AVFoundation、MediaPlayer、Combine 等），未引入任何第三方 SDK。",
                                "应用不含追踪器，不会与第三方共享使用数据。"
                            ]
                        )
                        section(
                            title: "免责声明",
                            icon: "exclamationmark.triangle.fill",
                            paragraphs: [
                                "本应用按“现状”提供，不对第三方接口的准确性、可用性、安全性或合法性作任何保证。",
                                "因配置第三方音源、下载或播放内容产生的任何版权、服务条款或其他问题，由使用者自行承担。",
                                "请自行备份重要数据。重置应用或删除应用会清空本地记录且无法恢复。"
                            ]
                        )
                        footer
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 26)
                }
                .scrollIndicators(.hidden)
            }
            .navigationTitle("使用声明")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                    .font(LXFont.body(14, weight: .semibold))
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private var introCard: some View {
        HStack(alignment: .top, spacing: 12) {
            SourceIcon(symbol: "checkmark.shield.fill", tint: settings.settings.accent.primary, size: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text("透明、可控、只为本地使用")
                    .font(LXFont.title(18))
                    .foregroundStyle(LXPalette.textPrimary)
                Text("RoyM音乐是一款本地优先的原生 iOS 音乐播放器。以下是关于数据、版权和第三方音源的说明。")
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .lxGlass(radius: 24)
    }

    private func section(title: String, icon: String, paragraphs: [String]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(settings.settings.accent.primary)
                Text(title)
                    .font(LXFont.title(18))
                    .foregroundStyle(LXPalette.textPrimary)
            }

            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                    Text(paragraph)
                        .font(LXFont.caption(12))
                        .foregroundStyle(LXPalette.textSecondary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(16)
        .lxGlass(radius: 24)
    }

    private var footer: some View {
        Text("RoyM音乐 v\(appVersion) · 自签名个人使用版本")
            .font(LXFont.caption(11))
            .foregroundStyle(LXPalette.textTertiary)
            .frame(maxWidth: .infinity)
            .padding(.top, 4)
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        ?? "1.1.0"
    }
}
