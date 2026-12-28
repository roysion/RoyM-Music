import SwiftUI

struct UsageStatementView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        introCard
                        section(
                            title: "隐私与数据",
                            icon: "lock.shield.fill",
                            paragraphs: [
                                "RoyM音乐不收集、不上传任何个人信息，也不包含账号、广告或数据统计 SDK。",
                                "收藏、歌单、播放记录、JSON 音源配置、洛雪 JS 脚本内容、MusicFree 插件与订阅内容、MusicFree 用户变量（Cookie / Token 等）、下载文件与本地导入的音乐只保存在当前设备。删除应用会同时删除这些数据。",
                                "音效处理、音量均衡、交叉淡入淡出与每周收听报告都在设备本地完成；锁屏 / 灵动岛歌词通过系统 Live Activity 显示当前歌曲与歌词，不会额外上传数据。播放日志（用于周报）只保存在本机，可在重置时清除。",
                                "网络请求会在搜索、播放、下载、测速与获取歌词时发送到你添加或启用的音源：JSON 音源地址、洛雪 JS 音源脚本代码指定的地址、MusicFree 插件与订阅指定的地址，以及内置的酷我、酷狗、QQ音乐、网易云音乐、咪咕音乐和汽水音乐搜索接口（仅在启用了声明支持对应平台的洛雪 JS 音源时使用）。导入、初始化或解析播放地址时，JS 脚本与 MusicFree 插件也可能按其代码向指定地址发起请求，并可能读取你在应用内填写的 MusicFree 用户变量（Cookie / Token 等）。",
                                "如果你开启「在线歌词」，对于音源没有提供歌词的歌曲，应用会把歌曲标题、歌手、专辑与时长发送到 lrclib.net（LRCLIB 开源歌词库）以查找歌词；不会发送设备标识、账号、播放记录或位置信息。可在「设置 → 歌词」中关闭在线歌词。",
                                "应用启动或回到前台时会匿名访问 GitHub 的公开 Releases 接口检查新版本，下载更新时访问对应的 GitHub 发布资源；这些更新请求不会上传设备标识、播放记录或任何个人信息。内置示例音源（如启用）完全离线。"
                            ]
                        )
                        section(
                            title: "音源与版权",
                            icon: "antenna.radiowaves.left.and.right",
                            paragraphs: [
                                "应用不内置音乐内容、音乐平台账号或受版权保护的内容。为了支持洛雪 JS 自定义源，应用内置了面向酷我、酷狗、QQ音乐、网易云音乐、咪咕音乐和汽水音乐的搜索适配，仅用于获取歌曲信息并辅助脚本解析播放地址；这些适配只会在用户导入并启用声明支持对应平台的洛雪 JS 音源时使用。MusicFree 插件由使用者导入，其搜索、取流与歌词请求由插件代码发起；汽水 MusicFree 插件在自身接口失败时可能使用应用内置的汽水搜索 / 取流 / 歌词回退。线上音源由使用者自行导入、配置并启用。",
                                "请仅接入你有权访问的服务，并遵守服务条款、当地法律与版权规定。不要使用本应用获取或传播未经授权的内容。",
                                "洛雪 JS 自定义源与 MusicFree 插件在本地 JavaScriptCore 中运行，脚本 / 插件可以向其代码指定的网络地址发起请求。请只导入来源可信的脚本与插件；脚本 / 插件产生的数据请求与行为由作者和使用者负责。",
                                "第三方音源、内置搜索适配所依赖接口的可用性、内容与合法性由使用者自行判断，应用无法保证其持续可用。"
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
                                "应用使用 Apple 系统框架（SwiftUI、AVFoundation、MediaPlayer、Combine、JavaScriptCore、CommonCrypto、ActivityKit、WidgetKit 等），未引入第三方二进制 SDK。洛雪 JS 运行时与平台搜索兼容层在实现时参考了 LX Music（Apache-2.0）、lx_music-for-dsh（Apache-2.0）以及 Beans Music（MIT）；相关许可与声明见项目仓库的 THIRD_PARTY_NOTICES.md。在线歌词使用 LRCLIB（https://lrclib.net）提供的公开 API，其服务端源码以 MIT 许可开源（tranxuanthang/lrclib），应用不包含其代码。",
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
        .lxCard(radius: 24, shadow: false)
    }

    private func section(title: String, icon: String, paragraphs: [String]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(settings.settings.accent.primary)
                Text(AppLocalization.string(title))
                    .font(LXFont.title(18))
                    .foregroundStyle(LXPalette.textPrimary)
            }

            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                    Text(AppLocalization.string(paragraph))
                        .font(LXFont.caption(12))
                        .foregroundStyle(LXPalette.textSecondary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(16)
        .lxCard(radius: 24, shadow: false)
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
        ?? "2.7.0"
    }
}
