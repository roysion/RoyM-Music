import SwiftUI
import Foundation
import UIKit

struct SourceGuideView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settings: SettingsStore

    @State private var copied = false

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        introCard
                        placeholdersCard
                        routingCard
                        mappingCard
                        sampleCard
                        notesCard
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 26)
                }
                .scrollIndicators(.hidden)
            }
            .navigationTitle("JSON 音源配置说明")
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
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                SourceIcon(symbol: "curlybraces", tint: settings.settings.accent.primary, size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text("一个 JSON 描述一个音源")
                        .font(LXFont.title(18))
                        .foregroundStyle(LXPalette.textPrimary)
                    Text("应用按配置生成搜索、播放与歌词请求")
                        .font(LXFont.caption(12))
                        .foregroundStyle(LXPalette.textSecondary)
                }
            }

            Text("音源配置包含名称与 id、若干条线路、支持的音质，以及 search / stream / lyric 三个接口模板。可选配置 health 接口用于测速。保存时只做格式校验，不联网；保存后会自动测速并开始选路。洛雪 JS 自定义源与 MusicFree 插件使用另一种协议，请在「音源」页对应入口导入。")
                .font(LXFont.caption(12))
                .foregroundStyle(LXPalette.textSecondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .lxCard(radius: 24, shadow: false)
    }

    private var placeholdersCard: some View {
        sectionCard(title: "可用占位符", icon: "text.badge.plus") {
            VStack(alignment: .leading, spacing: 9) {
                placeholderRow("{query}", "搜索关键词，来自输入框")
                placeholderRow("{limit}", "本次搜索的最大条数")
                placeholderRow("{page}", "页码，当前固定为 1")
                placeholderRow("{id}", "歌曲的远端 id（来自 search.fields.id）")
                placeholderRow("{quality}", "音质：128k / 320k / flac / flac24bit")
                placeholderRow("{title}", "歌曲名，可用于部分特殊接口")
                placeholderRow("{artist}", "歌手名，可用于部分特殊接口")
            }

            Text("占位符可以写在 path、query、headers 和 body 中。path 与 query 中的值会自动进行 URL 编码；body 中的值会按 JSON 字符串转义。")
                .font(LXFont.caption(11))
                .foregroundStyle(LXPalette.textTertiary)
                .lineSpacing(3)
                .padding(.top, 2)
        }
    }

    private func placeholderRow(_ token: String, _ description: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(token)
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(settings.settings.accent.primary)
                .frame(width: 84, alignment: .leading)
            Text(AppLocalization.string(description))
                .font(LXFont.caption(11))
                .foregroundStyle(LXPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var routingCard: some View {
        sectionCard(title: "线路与自动选路", icon: "bolt.fill") {
            VStack(alignment: .leading, spacing: 9) {
                bullet("每条线路是一条独立的 baseURL；搜索与播放失败时会自动尝试下一条。")
                bullet("自动选路默认开启：应用优先使用实测延迟低、近期没有失败的线路。")
                bullet("在音源详情关闭自动选路后，可手动指定优先线路；它仍然会在失败时回退。")
                bullet("搜索结果会按「歌名 + 歌手」合并：同一首歌来自多个音源时，播放会依次尝试这些音源。")
                bullet("播放时先尝试所选音质，再尝试更低音质；音源只提供更高音质时也会作为后备。")
                bullet("health 不填时用 GET / 做可达性检查；填了 health 则要求返回 2xx/3xx。")
            }
        }
    }

    private var mappingCard: some View {
        sectionCard(title: "字段映射", icon: "list.bullet.rectangle") {
            VStack(alignment: .leading, spacing: 9) {
                bullet("search.itemsPath 指向歌曲数组，例如 data.items；接口直接返回数组时留空字符串。")
                bullet("fields.id / title / artist 必填，album / cover / duration 可选。取值使用点路径，例如 data.artist.name 或 artists.0.name。")
                bullet("durationUnit 可为 seconds 或 milliseconds；不填默认为 seconds。")
                bullet("封面地址可以是绝对地址，也可以是以线路 baseURL 为基准的相对地址。")
                bullet("stream.urlPath 留空时，接口可直接返回纯文本音频 URL；否则默认读取 JSON 中的 data.url。")
                bullet("lyric.lyricPath 留空时，接口可直接返回 LRC 文本；否则默认读取 data.lyric，可选 translationPath。")
            }
        }
    }

    private var sampleCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(settings.settings.accent.primary)
                    Text("示例配置")
                        .font(LXFont.title(18))
                        .foregroundStyle(LXPalette.textPrimary)
                }
                Spacer()
                Button {
                    UIPasteboard.general.string = MusicSourceConfig.sampleJSON
                    Haptic.success()
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                        copied = false
                    }
                } label: {
                    Label(
                        copied ? String(localized: "已复制") : String(localized: "复制"),
                        systemImage: copied ? "checkmark" : "doc.on.doc"
                    )
                        .font(LXFont.caption(11, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(LXPalette.card.opacity(0.72)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8))
                }
                .buttonStyle(.plain)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                Text(MusicSourceConfig.sampleJSON)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(LXPalette.textPrimary)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .padding(14)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .background {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(LXPalette.card.opacity(0.58))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(LXPalette.stroke, lineWidth: 0.8)
            }

            Text("示例中的线路地址只是占位示例，请替换成你自己的 API 服务。仓库的 server/ 目录包含一个可直接运行的参考实现。")
                .font(LXFont.caption(11))
                .foregroundStyle(LXPalette.textTertiary)
                .lineSpacing(3)
        }
        .padding(16)
        .lxCard(radius: 24, shadow: false)
    }

    private var notesCard: some View {
        sectionCard(title: "返回格式示例", icon: "server.rack") {
            codeBlock("""
            // GET /api/search?q=海&limit=20
            {
              "data": {
                "items": [
                  {
                    "id": "1001",
                    "title": "凌晨四点的海",
                    "artist": "林间电波",
                    "album": "潮汐来信",
                    "cover": "/covers/1001.jpg",
                    "duration": 214
                  }
                ]
              }
            }

            // GET /api/stream/1001?quality=320k
            { "data": { "url": "https://cdn.example.com/1001.mp3" } }
            """)

            Text("search、stream、lyric 接口的响应必须能解析为 JSON（除非对应的 urlPath / lyricPath 留空，使用纯文本响应）。请求超时：搜索 20 秒、播放地址 15 秒、歌词 15 秒、测速 6 秒。")
                .font(LXFont.caption(11))
                .foregroundStyle(LXPalette.textTertiary)
                .lineSpacing(3)
                .padding(.top, 2)
        }
    }

    private func codeBlock(_ code: String) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Text(code)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(LXPalette.textPrimary)
                .lineSpacing(3)
                .textSelection(.enabled)
                .padding(14)
                .fixedSize(horizontal: true, vertical: false)
        }
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(LXPalette.card.opacity(0.58))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(LXPalette.stroke, lineWidth: 0.8)
        }
    }

    private func sectionCard<Content: View>(
        title: String,
        icon: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(settings.settings.accent.primary)
                Text(AppLocalization.string(title))
                    .font(LXFont.title(18))
                    .foregroundStyle(LXPalette.textPrimary)
            }
            content()
        }
        .padding(16)
        .lxCard(radius: 24, shadow: false)
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(settings.settings.accent.primary.opacity(0.7))
                .frame(width: 4, height: 4)
                .padding(.top, 6)
            Text(AppLocalization.string(text))
                .font(LXFont.caption(11.5))
                .foregroundStyle(LXPalette.textSecondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
