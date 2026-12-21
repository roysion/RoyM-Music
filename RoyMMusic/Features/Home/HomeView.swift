import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var player: PlaybackController
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager

    private let demo = DemoLibrary.shared

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    header
                        .padding(.horizontal, 20)
                    searchButton
                        .padding(.horizontal, 20)
                    hero
                        .padding(.horizontal, 20)
                    quickActions
                        .padding(.horizontal, 20)

                    if !library.history.isEmpty {
                        recentSection
                    }

                    recommendedSection

                    sourceStatusCard
                        .padding(.horizontal, 20)

                    disclaimer
                        .padding(.horizontal, 26)
                }
                .padding(.top, 8)
                .padding(.bottom, 26)
            }
            .scrollIndicators(.hidden)
            .background(Color.clear)
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(lxGreeting())
                    .font(LXFont.display(30))
                    .foregroundStyle(LXPalette.textPrimary)
                Text(lxTodayLabel())
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
            }

            Spacer(minLength: 4)

            HStack(spacing: 8) {
                Button {
                    Haptic.light()
                    app.selectedTab = .sources
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(sourceDotColor)
                            .frame(width: 6, height: 6)
                        Text(sourcePillText)
                            .font(LXFont.caption(11, weight: .semibold))
                            .foregroundStyle(LXPalette.textSecondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 36)
                    .background(Capsule().fill(.ultraThinMaterial))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("音源状态：\(sourcePillText)")

                LXIconButton(systemName: "gearshape.fill") {
                    app.isSettingsPresented = true
                }
            }
        }
    }

    private var sourcePillText: String {
        if registry.onlineSourceCount == 0 { return "示例音源" }
        if registry.isTesting { return "测速中" }
        let summary = registry.healthSummary
        if summary.lineCount > 0, summary.reachableCount == 0 { return "线路待测" }
        return "\(registry.onlineSourceCount) 个音源"
    }

    private var sourceDotColor: Color {
        if registry.onlineSourceCount == 0 { return LXPalette.success }
        if registry.isTesting { return LXPalette.warning }
        let summary = registry.healthSummary
        if summary.lineCount > 0, summary.reachableCount == 0 { return LXPalette.warning }
        return LXPalette.success
    }

    // MARK: - Search entry

    private var searchButton: some View {
        Button {
            Haptic.light()
            app.selectedTab = .search
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(LXPalette.textTertiary)

                Text("搜索歌曲、歌手、专辑")
                    .font(LXFont.body(15))
                    .foregroundStyle(LXPalette.textSecondary)

                Spacer(minLength: 8)

                Text("搜索")
                    .font(LXFont.caption(11, weight: .bold))
                    .foregroundStyle(settings.settings.accent.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(settings.settings.accent.primary.opacity(0.14)))
            }
            .padding(.horizontal, 16)
            .frame(height: 50)
            .background {
                Capsule()
                    .fill(.ultraThinMaterial)
                    .overlay {
                        Capsule().fill(LXPalette.card.opacity(0.34))
                    }
            }
            .overlay {
                Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
            }
            .shadow(color: Color.black.opacity(0.07), radius: 14, x: 0, y: 8)
        }
        .buttonStyle(PressableButtonStyle(scale: 0.99))
    }

    // MARK: - Featured hero

    private var hero: some View {
        Button {
            playFeatured()
        } label: {
            GeometryReader { proxy in
                ZStack(alignment: .bottomLeading) {
                    ArtworkImage(track: demo.featured)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()

                    LinearGradient(
                        stops: [
                            .init(color: Color.black.opacity(0.02), location: 0),
                            .init(color: Color.black.opacity(0.12), location: 0.34),
                            .init(color: Color.black.opacity(0.64), location: 0.68),
                            .init(color: Color.black.opacity(0.93), location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )

                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            CapsuleTag(text: "今日精选", icon: "sparkles", tint: .white, filled: true)
                            Spacer()
                            Image(systemName: "waveform")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.7))
                        }

                        Spacer()

                        Text("RoyM音乐精选 · 第 01 期")
                            .font(LXFont.caption(11, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.65))
                            .textCase(.uppercase)
                            .tracking(1.2)

                        Text(demo.featured.title)
                            .font(LXFont.display(34))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .padding(.top, 6)

                        Text("\(demo.featured.artist) · \(demo.featured.displayAlbum)")
                            .font(LXFont.body(14, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.72))
                            .padding(.top, 4)

                        HStack(spacing: 10) {
                            HStack(spacing: 7) {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 11, weight: .bold))
                                Text("立即播放")
                                    .font(LXFont.body(14, weight: .semibold))
                            }
                            .foregroundStyle(Color(hex: "#17171F"))
                            .padding(.horizontal, 16)
                            .frame(height: 40)
                            .background(Capsule().fill(Color.white.opacity(0.96)))

                            Text("8 首原创曲目")
                                .font(LXFont.caption(11, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.7))
                        }
                        .padding(.top, 16)
                    }
                    .padding(20)
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
            .frame(height: 356)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 32, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
            }
            .shadow(color: Color.black.opacity(0.28), radius: 28, x: 0, y: 16)
        }
        .buttonStyle(PressableButtonStyle(scale: 0.985))
        .accessibilityLabel("今日精选：\(demo.featured.title)，点击播放")
    }

    private func playFeatured() {
        Haptic.medium()
        player.play(demo.featured, in: demo.tracks)
        app.openPlayer()
    }

    // MARK: - Quick actions

    private var quickActions: some View {
        HStack(spacing: 11) {
            QuickActionCard(
                title: "我的收藏",
                count: library.favorites.count,
                icon: "heart.fill",
                tint: Color(hex: "#FF6B8B")
            ) {
                app.openLibrary(.favorites)
            }

            QuickActionCard(
                title: "最近播放",
                count: library.history.count,
                icon: "clock.arrow.circlepath",
                tint: Color(hex: "#8B5CF6")
            ) {
                app.openLibrary(.recent)
            }

            QuickActionCard(
                title: "离线下载",
                count: downloads.items.count,
                icon: "arrow.down.circle.fill",
                tint: Color(hex: "#38BDF8")
            ) {
                app.openLibrary(.downloads)
            }
        }
    }

    // MARK: - Recent shelf

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(
                title: "最近播放",
                actionTitle: "查看全部",
                action: { app.openLibrary(.recent) }
            )
            .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(Array(library.history.prefix(8))) { track in
                        Button {
                            Haptic.light()
                            player.play(track, in: library.history)
                        } label: {
                            recentCard(track)
                        }
                        .buttonStyle(PressableButtonStyle())
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 4)
            }
        }
    }

    private func recentCard(_ track: Track) -> some View {
        let isActive = player.currentTrack?.identityKey == track.identityKey
        return VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                ArtworkView(track: track, size: 142, cornerRadius: 22)
                if isActive {
                    Circle()
                        .fill(Color.black.opacity(0.62))
                        .frame(width: 30, height: 30)
                        .overlay {
                            PlayingIndicator(isPlaying: player.isPlaying)
                        }
                        .padding(8)
                }
            }

            Text(track.title)
                .font(LXFont.body(14, weight: .semibold))
                .foregroundStyle(isActive ? settings.settings.accent.primary : LXPalette.textPrimary)
                .lineLimit(1)

            Text(track.artist)
                .font(LXFont.caption(11))
                .foregroundStyle(LXPalette.textSecondary)
                .lineLimit(1)
        }
        .frame(width: 142, alignment: .leading)
    }

    // MARK: - Recommendations

    private var recommendedSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(
                title: "为你推荐",
                subtitle: "来自内置示例音源的原创合成曲目"
            )
            .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 16) {
                    ForEach(demo.recommended) { track in
                        Button {
                            Haptic.light()
                            player.play(track, in: demo.tracks)
                        } label: {
                            recommendationCard(track)
                        }
                        .buttonStyle(PressableButtonStyle())
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 4)
            }
        }
    }

    private func recommendationCard(_ track: Track) -> some View {
        let isActive = player.currentTrack?.identityKey == track.identityKey
        return VStack(alignment: .leading, spacing: 9) {
            ZStack(alignment: .bottomTrailing) {
                ArtworkView(track: track, size: 162, cornerRadius: 24)

                Circle()
                    .fill(Color.white.opacity(0.94))
                    .frame(width: 36, height: 36)
                    .overlay {
                        if isActive {
                            PlayingIndicator(isPlaying: player.isPlaying)
                        } else {
                            Image(systemName: "play.fill")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(Color(hex: "#16161E"))
                                .offset(x: 1)
                        }
                    }
                    .shadow(color: Color.black.opacity(0.2), radius: 7, x: 0, y: 3)
                    .padding(10)
            }

            Text(track.title)
                .font(LXFont.body(14, weight: .semibold))
                .foregroundStyle(isActive ? settings.settings.accent.primary : LXPalette.textPrimary)
                .lineLimit(1)

            Text("\(track.artist) · \(track.displayAlbum)")
                .font(LXFont.caption(11))
                .foregroundStyle(LXPalette.textSecondary)
                .lineLimit(1)
        }
        .frame(width: 162, alignment: .leading)
    }

    // MARK: - Source status

    private var sourceStatusCard: some View {
        Button {
            Haptic.light()
            app.selectedTab = .sources
        } label: {
            HStack(spacing: 14) {
                SourceIcon(symbol: "network", tint: settings.settings.accent.primary, size: 44)

                VStack(alignment: .leading, spacing: 4) {
                    Text("自动最优线路")
                        .font(LXFont.body(15, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                    Text(sourceStatusDetail)
                        .font(LXFont.caption(12))
                        .foregroundStyle(LXPalette.textSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 6)

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(LXPalette.textTertiary)
            }
            .padding(16)
            .lxGlass(radius: 24)
        }
        .buttonStyle(PressableButtonStyle(scale: 0.985))
    }

    private var sourceStatusDetail: String {
        let summary = registry.healthSummary
        if summary.sourceCount == 0 {
            return "尚未启用 JSON 音源 · 点击管理音源或洛雪 JS 音源"
        }
        if registry.isTesting {
            return "正在检测各条线路的延迟…"
        }
        guard summary.lineCount > 0 else { return "\(summary.sourceCount) 个音源" }
        var text = "\(summary.sourceCount) 个音源 · \(summary.reachableCount)/\(summary.lineCount) 条线路可用"
        if let latency = summary.averageLatencyMs {
            text += " · 平均 \(latency) ms"
        }
        return text
    }

    private var disclaimer: some View {
        Text("示例曲目、歌词与封面均为原创合成内容，仅作功能演示。\n所有线上音源均由你自行配置，请遵守当地法律与版权规定。")
            .font(.system(size: 10.5, weight: .regular))
            .foregroundStyle(LXPalette.textTertiary)
            .multilineTextAlignment(.center)
            .lineSpacing(3)
            .frame(maxWidth: .infinity)
    }
}

private struct QuickActionCard: View {
    let title: String
    let count: Int
    let icon: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button {
            Haptic.light()
            action()
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                ZStack {
                    Circle()
                        .fill(tint.opacity(0.16))
                        .frame(width: 36, height: 36)
                    Image(systemName: icon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(tint)
                }

                Spacer(minLength: 2)

                Text("\(count)")
                    .font(LXFont.title(23))
                    .foregroundStyle(LXPalette.textPrimary)
                    .monospacedDigit()
                    .contentTransition(.numericText())

                Text(title)
                    .font(LXFont.caption(11, weight: .medium))
                    .foregroundStyle(LXPalette.textSecondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .frame(height: 118)
            .lxGlass(radius: 22)
        }
        .buttonStyle(PressableButtonStyle(scale: 0.97))
    }
}
