import SwiftUI
import Foundation

struct LyricsPane: View {
    let lyrics: ParsedLyrics?
    let isLoading: Bool
    let currentTime: TimeInterval
    let showTranslation: Bool
    let onSeek: (TimeInterval) -> Void

    @EnvironmentObject private var settings: SettingsStore

    private var activeIndex: Int? {
        guard let lyrics, lyrics.isSynced else { return nil }
        return lyrics.lines.lastIndex { $0.time <= currentTime + 0.15 }
    }

    var body: some View {
        Group {
            if isLoading {
                loadingView
            } else if let lyrics, !lyrics.isEmpty {
                lyricsView(lyrics)
            } else {
                emptyView
            }
        }
    }

    private var loadingView: some View {
        VStack(spacing: 12) {
            ProgressView()
                .tint(Color.white.opacity(0.8))
            Text("正在加载歌词…")
                .font(LXFont.caption(12, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.5))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyView: some View {
        VStack(spacing: 12) {
            Image(systemName: "quote.bubble")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.28))
            Text("暂无歌词")
                .font(LXFont.title(21))
                .foregroundStyle(Color.white.opacity(0.8))
            Text(emptyMessage)
                .font(LXFont.caption(12))
                .foregroundStyle(Color.white.opacity(0.42))
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .padding(.horizontal, 30)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyMessage: String {
        if settings.settings.useOnlineLyrics {
            return "已尝试音源自带歌词和在线歌词库，暂未找到这首歌的歌词。"
        }
        return "当前音源未提供歌词，在线歌词已在设置中关闭。"
    }

    private func lyricsView(_ lyrics: ParsedLyrics) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 24) {
                    ForEach(lyrics.lines) { line in
                        lyricLine(line, isActive: line.id == activeIndex, isSynced: lyrics.isSynced)
                            .id(line.id)
                    }
                }
                .padding(.vertical, 130)
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.12),
                        .init(color: .black, location: 0.88),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .onAppear {
                DispatchQueue.main.async {
                    scrollToActive(lyrics, proxy: proxy, animated: false)
                }
            }
            .onChange(of: activeIndex) { _, _ in
                scrollToActive(lyrics, proxy: proxy, animated: true)
            }
        }
    }

    @ViewBuilder
    private func lyricLine(_ line: LyricsLine, isActive: Bool, isSynced: Bool) -> some View {
        if isSynced {
            Button {
                Haptic.light()
                onSeek(line.time)
            } label: {
                lineContent(line, isActive: isActive)
            }
            .buttonStyle(.plain)
        } else {
            lineContent(line, isActive: false)
        }
    }

    private func lineContent(_ line: LyricsLine, isActive: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if isActive {
                Capsule()
                    .fill(settings.settings.accent.gradient)
                    .frame(width: 20, height: 3)
                    .padding(.bottom, 2)
                    .transition(.opacity.combined(with: .scale(scale: 0.7)))
            }

            Text(line.text)
                .font(isActive ? LXFont.title(25, weight: .bold) : LXFont.title(21, weight: .semibold))
                .foregroundStyle(isActive ? Color.white : Color.white.opacity(0.36))
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)

            if showTranslation, let translation = line.translation, !translation.isEmpty {
                Text(translation)
                    .font(LXFont.body(isActive ? 15 : 13, weight: .medium))
                    .foregroundStyle(isActive ? Color.white.opacity(0.7) : Color.white.opacity(0.26))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeInOut(duration: 0.25), value: isActive)
    }

    private func scrollToActive(_ lyrics: ParsedLyrics, proxy: ScrollViewProxy, animated: Bool) {
        let target = activeIndex ?? lyrics.lines.first?.id
        guard let target else { return }
        if animated {
            withAnimation(.spring(response: 0.55, dampingFraction: 0.88)) {
                proxy.scrollTo(target, anchor: .center)
            }
        } else {
            proxy.scrollTo(target, anchor: .center)
        }
    }
}
