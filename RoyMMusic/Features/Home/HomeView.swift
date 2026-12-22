import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var player: PlaybackController
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var homeFeed: HomeFeedStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showCharts = false
    @State private var carouselIndex = 0
    @State private var recommendationOffset = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header
                        .padding(.horizontal, 20)
                    searchButton
                        .padding(.horizontal, 20)
                    heroSection
                        .padding(.horizontal, 20)

                    if let message = homeFeed.errorMessage {
                        homeErrorBanner(message)
                            .padding(.horizontal, 20)
                    }

                    chartsEntry
                        .padding(.horizontal, 20)

                    ForEach(homeFeed.sections) { section in
                        feedSection(section)
                    }

                    quickActions
                        .padding(.horizontal, 20)

                    if !library.history.isEmpty {
                        recentSection
                    }

                    sourceStatusCard
                        .padding(.horizontal, 20)

                    disclaimer
                        .padding(.horizontal, 26)
                }
                .padding(.top, 8)
                .padding(.bottom, 26)
            }
            .scrollIndicators(.hidden)
            .background(alignment: .top) {
                ambientBackground
            }
            .toolbar(.hidden, for: .navigationBar)
            .refreshable {
                await homeFeed.refresh(registry: registry)
            }
            .task(id: registry.homeSourceSignature) {
                await homeFeed.refreshIfNeeded(registry: registry)
            }
            .onChange(of: app.selectedTab) { _, newValue in
                guard newValue == .home else { return }
                Task { await homeFeed.refreshIfNeeded(registry: registry) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
                Task { await homeFeed.refreshIfNeeded(registry: registry) }
            }
            .onChange(of: homeFeed.playbackTracks.map(\.identityKey)) { _, _ in
                resetHomePaging()
            }
            .sheet(isPresented: $showCharts) {
                ChartsView(onClose: { showCharts = false })
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
        }
    }

    private var chartsEntry: some View {
        Button {
            Haptic.light()
            showCharts = true
        } label: {
            HStack(spacing: 12) {
                SourceIcon(
                    symbol: "chart.bar.fill",
                    tint: settings.settings.accent.primary,
                    size: 44
                )
                VStack(alignment: .leading, spacing: 3) {
                    Text("排行榜")
                        .font(LXFont.body(15, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                    Text("热歌 · 新歌 · 飙升 · 经典 · 多平台")
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(LXPalette.textTertiary)
            }
            .padding(14)
            .lxGlass(radius: 22)
        }
        .buttonStyle(PressableButtonStyle(scale: 0.985))
        .accessibilityLabel("打开排行榜")
    }

    // MARK: - Ambient cover

    @ViewBuilder
    private var ambientBackground: some View {
        if let hero = homeFeed.hero {
            GeometryReader { proxy in
                ArtworkImage(track: hero)
                    .frame(width: proxy.size.width, height: 520)
                    .clipped()
                    .blur(radius: 72)
                    .opacity(colorScheme == .light ? 0.14 : 0.30)
                    .mask {
                        LinearGradient(
                            stops: [
                                .init(color: .black, location: 0),
                                .init(color: .black.opacity(0.65), location: 0.45),
                                .init(color: .clear, location: 1)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
            }
            .frame(height: 520)
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(lxGreeting())
                    .font(LXFont.caption(12, weight: .semibold))
                    .foregroundStyle(settings.settings.accent.primary)
                Text("发现")
                    .font(LXFont.display(34))
                    .foregroundStyle(LXPalette.textPrimary)
                Text(lxTodayLabel())
                    .font(LXFont.caption(11))
                    .foregroundStyle(LXPalette.textTertiary)
            }

            Spacer(minLength: 4)

            HStack(spacing: 8) {
                sourcePill
                LXIconButton(systemName: "gearshape.fill") {
                    app.isSettingsPresented = true
                }
            }
        }
    }

    private var sourcePill: some View {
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
    }

    private var sourcePillText: String {
        if registry.onlineSourceCount == 0 {
            return registry.isBuiltinSourceEnabled ? "示例音源" : "无音源"
        }
        if registry.isTesting { return "测速中" }
        let summary = registry.healthSummary
        if summary.lineCount > 0, summary.reachableCount == 0 {
            let lxCount = max(0, registry.onlineSourceCount - summary.sourceCount)
            return lxCount > 0 ? "JSON 待测" : "线路待测"
        }
        return "\(registry.onlineSourceCount) 个音源"
    }

    private var sourceDotColor: Color {
        if registry.onlineSourceCount == 0 {
            return registry.isBuiltinSourceEnabled ? LXPalette.success : LXPalette.textTertiary
        }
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

    // MARK: - Today's Picks carousel / empty state

    private static let carouselPageLimit = 5

    /// The first five tracks of the feed queue drive the cover carousel. When
    /// the queue is still short they all fit on fewer pages; the daily hero is
    /// always available as a one-page fallback while the rest is loading.
    private var carouselTracks: [Track] {
        let tracks = Array(homeFeed.playbackTracks.prefix(Self.carouselPageLimit))
        if !tracks.isEmpty { return tracks }
        if let hero = homeFeed.hero { return [hero] }
        return []
    }

    @ViewBuilder
    private var heroSection: some View {
        if homeFeed.hero != nil, !carouselTracks.isEmpty {
            heroCarousel
        } else if homeFeed.isLoading {
            HomeHeroSkeleton()
        } else {
            homeEmptyCard
        }
    }

    private var heroCarousel: some View {
        let tracks = carouselTracks
        return VStack(spacing: 8) {
            TabView(selection: carouselSelection) {
                ForEach(Array(tracks.enumerated()), id: \.offset) { index, track in
                    heroCard(track)
                        .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: 356)
            .task(id: carouselIndex) {
                guard carouselTracks.count > 1 else { return }
                try? await Task.sleep(nanoseconds: 5_500_000_000)
                guard !Task.isCancelled else { return }
                advanceCarousel()
            }

            if tracks.count > 1 {
                carouselDots(count: tracks.count, activeIndex: clampedCarouselIndex)
            }
        }
    }

    /// Keeps the page selection in range if the feed shrinks while the
    /// carousel is showing a later page.
    private var carouselSelection: Binding<Int> {
        Binding(
            get: { clampedCarouselIndex },
            set: { carouselIndex = $0 }
        )
    }

    private var clampedCarouselIndex: Int {
        let count = carouselTracks.count
        guard count > 0 else { return 0 }
        return min(max(carouselIndex, 0), count - 1)
    }

    private func advanceCarousel() {
        let count = carouselTracks.count
        guard count > 1 else { return }
        let next = (clampedCarouselIndex + 1) % count
        if reduceMotion {
            carouselIndex = next
        } else {
            withAnimation(.easeInOut(duration: 0.45)) {
                carouselIndex = next
            }
        }
    }

    private func carouselDots(count: Int, activeIndex: Int) -> some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { index in
                Capsule()
                    .fill(
                        index == activeIndex
                            ? settings.settings.accent.primary
                            : LXPalette.textTertiary.opacity(0.32)
                    )
                    .frame(width: index == activeIndex ? 18 : 6, height: 6)
                    .animation(
                        reduceMotion ? nil : .easeInOut(duration: 0.25),
                        value: activeIndex
                    )
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityHidden(true)
    }

    private func heroCard(_ track: Track) -> some View {
        Button {
            playHero(track)
        } label: {
            GeometryReader { proxy in
                ZStack(alignment: .bottomLeading) {
                    ArtworkImage(track: track)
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
                            if homeFeed.isLoading {
                                ProgressView()
                                    .tint(.white)
                                    .scaleEffect(0.78)
                            } else {
                                Image(systemName: "waveform")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(Color.white.opacity(0.7))
                            }
                        }

                        Spacer()

                        Text(
                            homeFeed.isDemoFallback
                                ? "内置示例音源 · 离线可用"
                                : "\(homeFeed.dailyThemeTitle) · \(heroSourceLabel(for: track))"
                        )
                            .font(LXFont.caption(11, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.65))
                            .tracking(1.2)
                            .lineLimit(1)

                        Text(track.title)
                            .font(LXFont.display(34))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .padding(.top, 6)

                        Text("\(track.artist) · \(track.displayAlbum)")
                            .font(LXFont.body(14, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.72))
                            .lineLimit(1)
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

                            Text("\(homeFeed.playbackTracks.count) 首推荐")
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
        .accessibilityLabel("今日精选：\(track.title)，点击播放")
    }

    private func heroSourceLabel(for track: Track) -> String {
        if homeFeed.isDemoFallback { return "内置示例音源" }
        if let hero = homeFeed.hero, hero.identityKey == track.identityKey {
            return homeFeed.heroSourceName ?? "RoyM音乐"
        }
        let name = registry.displayName(for: track.sourceID)
        switch name {
        case "未知音源", "不可用的音源":
            return "RoyM音乐"
        default:
            return name
        }
    }

    private func resetHomePaging() {
        carouselIndex = 0
        recommendationOffset = 0
    }

    private func playHero(_ track: Track) {
        Haptic.medium()
        player.play(track, in: homeFeed.playbackTracks)
        app.openPlayer()
    }

    private var homeEmptyCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                SourceIcon(
                    symbol: "sparkles",
                    tint: settings.settings.accent.primary,
                    size: 46
                )
                VStack(alignment: .leading, spacing: 4) {
                    Text("首页还没有内容")
                        .font(LXFont.body(16, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                    Text(emptyFeedMessage)
                        .font(LXFont.caption(12))
                        .foregroundStyle(LXPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .lineSpacing(3)
                }
            }

            HStack(spacing: 10) {
                homeSmallButton(
                    title: "管理音源",
                    icon: "plus.circle.fill",
                    filled: true
                ) {
                    app.selectedTab = .sources
                }
                if registry.onlineSourceCount > 0 {
                    homeSmallButton(title: "去搜索", icon: "magnifyingglass", filled: false) {
                        app.selectedTab = .search
                    }
                }
            }
        }
        .padding(16)
        .lxGlass(radius: 26)
    }

    private var emptyFeedMessage: String {
        if registry.onlineSourceCount == 0 {
            if registry.isBuiltinSourceEnabled {
                return "正在准备示例内容，下拉或稍后刷新即可。"
            }
            return "添加 JSON 音源或导入洛雪 JS 音源后，首页会自动更新今日精选和为你推荐。"
        }
        return "当前音源暂时没有返回推荐内容，可以下拉刷新或去搜索页面换一个关键词。"
    }

    private func homeSmallButton(
        title: String,
        icon: String,
        filled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            Haptic.light()
            action()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(LXFont.caption(12, weight: .semibold))
            }
            .foregroundStyle(filled ? Color.white : LXPalette.textPrimary)
            .padding(.horizontal, 13)
            .frame(height: 38)
            .background {
                if filled {
                    Capsule().fill(settings.settings.accent.gradient)
                } else {
                    Capsule().fill(.ultraThinMaterial)
                }
            }
            .overlay {
                Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
            }
        }
        .buttonStyle(PressableButtonStyle(scale: 0.97))
    }

    private func homeErrorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(LXPalette.warning)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                Text("推荐更新提示")
                    .font(LXFont.caption(11, weight: .semibold))
                    .foregroundStyle(LXPalette.textPrimary)
                Text(message)
                    .font(LXFont.caption(11))
                    .foregroundStyle(LXPalette.textSecondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4)

            Button("重试") {
                Haptic.light()
                Task { await homeFeed.refresh(registry: registry) }
            }
            .font(LXFont.caption(11, weight: .semibold))
            .foregroundStyle(settings.settings.accent.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(settings.settings.accent.primary.opacity(0.12)))
        }
        .padding(12)
        .background {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(LXPalette.warning.opacity(0.10))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(LXPalette.warning.opacity(0.24), lineWidth: 0.8)
        }
    }

    // MARK: - Dynamic sections

    @ViewBuilder
    private func feedSection(_ section: HomeFeedSection) -> some View {
        switch section.style {
        case .feed:
            recommendationModule(section)
        case .shelf:
            if section.id == "home-demo" {
                recommendationModule(section)
            } else {
                shelfSection(section)
            }
        }
    }

    private func shelfSection(_ section: HomeFeedSection) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: section.title, subtitle: section.subtitle)
                .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(section.tracks) { track in
                        Button {
                            playTrack(track)
                        } label: {
                            shelfCard(track)
                        }
                        .buttonStyle(PressableButtonStyle())
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: - Recommendation module

    private static let recommendationBatchSize = 5

    /// Everything in the feed queue except the daily hero. The store appends
    /// the hot "为你推荐" feed section before the 新歌 shelf, so the hot picks
    /// lead the pool and the module's first batch keeps its for-you identity.
    /// 换一批 then rotates through the rest of the non-hero queue.
    private var recommendationOrder: [Track] {
        guard let heroKey = homeFeed.hero?.identityKey else {
            return homeFeed.playbackTracks
        }
        return homeFeed.playbackTracks.filter { $0.identityKey != heroKey }
    }

    private var recommendationBatch: [Track] {
        let order = recommendationOrder
        guard !order.isEmpty else { return [] }
        let count = min(Self.recommendationBatchSize, order.count)
        let start = recommendationOffset % order.count
        return (0..<count).map { order[(start + $0) % order.count] }
    }

    private var canRotateRecommendations: Bool {
        recommendationOrder.count > Self.recommendationBatchSize
    }

    private var recommendationBatchKey: String {
        recommendationBatch.map(\.identityKey).joined(separator: "|")
    }

    private func rotateRecommendations() {
        guard canRotateRecommendations else { return }
        Haptic.selection()
        let next = recommendationOffset + Self.recommendationBatchSize
        if reduceMotion {
            recommendationOffset = next
        } else {
            withAnimation(.easeInOut(duration: 0.22)) {
                recommendationOffset = next
            }
        }
    }

    @ViewBuilder
    private func recommendationModule(_ section: HomeFeedSection) -> some View {
        let batch = recommendationBatch
        VStack(alignment: .leading, spacing: 12) {
            recommendationHeader(section)
                .padding(.horizontal, 20)

            if !batch.isEmpty {
                VStack(spacing: 12) {
                    if let featured = batch.first {
                        recommendationFeatureCard(featured)
                    }

                    let compact = Array(batch.dropFirst())
                    if !compact.isEmpty {
                        LazyVGrid(
                            columns: [
                                GridItem(.flexible(), spacing: 12, alignment: .top),
                                GridItem(.flexible(), spacing: 12, alignment: .top)
                            ],
                            spacing: 12
                        ) {
                            ForEach(compact) { track in
                                recommendationCard(track)
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .id(recommendationBatchKey)
                .transition(.opacity)
            }
        }
    }

    private func recommendationHeader(_ section: HomeFeedSection) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(section.title)
                        .font(LXFont.title(21))
                        .foregroundStyle(LXPalette.textPrimary)
                    CapsuleTag(
                        text: homeFeed.isDemoFallback ? "示例推荐" : "每日推荐",
                        icon: "sparkles",
                        tint: settings.settings.accent.primary
                    )
                }
                if let subtitle = section.subtitle {
                    Text(subtitle)
                        .font(LXFont.caption(12))
                        .foregroundStyle(LXPalette.textTertiary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if canRotateRecommendations {
                Button {
                    rotateRecommendations()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 10, weight: .bold))
                        Text("换一批")
                            .font(LXFont.caption(12, weight: .semibold))
                    }
                    .foregroundStyle(settings.settings.accent.primary)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(Capsule().fill(settings.settings.accent.primary.opacity(0.12)))
                    .overlay {
                        Capsule().strokeBorder(
                            settings.settings.accent.primary.opacity(0.22),
                            lineWidth: 0.8
                        )
                    }
                }
                .buttonStyle(PressableButtonStyle(scale: 0.96))
                .accessibilityLabel("换一批为你推荐")
                .accessibilityHint("在本机推荐队列中换一组，不会重新加载音源")
            }
        }
    }

    private func recommendationFeatureCard(_ track: Track) -> some View {
        let isActive = player.currentTrack?.identityKey == track.identityKey
        return Button {
            playTrack(track)
        } label: {
            ZStack(alignment: .bottomLeading) {
                ArtworkImage(track: track)
                    .frame(height: 200)
                    .frame(maxWidth: .infinity)
                    .clipped()

                LinearGradient(
                    stops: [
                        .init(color: Color.black.opacity(0.02), location: 0),
                        .init(color: Color.black.opacity(0.14), location: 0.4),
                        .init(color: Color.black.opacity(0.82), location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        CapsuleTag(
                            text: homeFeed.isDemoFallback ? "示例精选" : "今日主打",
                            icon: "sparkles",
                            tint: .white,
                            filled: true
                        )
                        Spacer(minLength: 8)
                        Circle()
                            .fill(Color.white.opacity(0.94))
                            .frame(width: 38, height: 38)
                            .overlay {
                                if isActive {
                                    PlayingIndicator(isPlaying: player.isPlaying)
                                } else {
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundStyle(Color(hex: "#16161E"))
                                        .offset(x: 1)
                                }
                            }
                            .shadow(color: Color.black.opacity(0.2), radius: 7, x: 0, y: 3)
                    }

                    Spacer(minLength: 0)

                    Text(track.title)
                        .font(LXFont.display(26))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text("\(track.artist) · \(track.displayAlbum)")
                        .font(LXFont.body(13, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.74))
                        .lineLimit(1)
                        .padding(.top, 3)
                }
                .padding(16)
            }
            .frame(height: 200)
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
            }
            .shadow(color: Color.black.opacity(0.20), radius: 18, x: 0, y: 10)
        }
        .buttonStyle(PressableButtonStyle(scale: 0.985))
        .accessibilityLabel("为你推荐主打：\(track.title)，\(track.artist)，点击播放")
        .accessibilityValue(isActive ? "正在播放" : "")
    }

    private func recommendationCard(_ track: Track) -> some View {
        let isActive = player.currentTrack?.identityKey == track.identityKey
        return Button {
            playTrack(track)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .bottomTrailing) {
                    ArtworkImage(track: track)
                        .frame(height: 124)
                        .frame(maxWidth: .infinity)
                        .clipped()

                    Circle()
                        .fill(Color.white.opacity(0.94))
                        .frame(width: 32, height: 32)
                        .overlay {
                            if isActive {
                                PlayingIndicator(isPlaying: player.isPlaying)
                            } else {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(Color(hex: "#16161E"))
                                    .offset(x: 1)
                            }
                        }
                        .shadow(color: Color.black.opacity(0.2), radius: 6, x: 0, y: 3)
                        .padding(8)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title)
                        .font(LXFont.body(14, weight: .semibold))
                        .foregroundStyle(
                            isActive ? settings.settings.accent.primary : LXPalette.textPrimary
                        )
                        .lineLimit(1)
                    Text(track.artist)
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.textSecondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(LXPalette.card.opacity(0.30))
                    }
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
            }
        }
        .buttonStyle(PressableButtonStyle(scale: 0.975))
        .accessibilityLabel("\(track.title)，\(track.artist)，点击播放")
        .accessibilityValue(isActive ? "正在播放" : "")
    }

    private func shelfCard(_ track: Track) -> some View {
        let isActive = player.currentTrack?.identityKey == track.identityKey
        return VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                ArtworkView(track: track, size: 152, cornerRadius: 24)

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

            Text(track.artist)
                .font(LXFont.caption(11))
                .foregroundStyle(LXPalette.textSecondary)
                .lineLimit(1)
        }
        .frame(width: 152, alignment: .leading)
    }

    private func playTrack(_ track: Track) {
        Haptic.light()
        player.play(track, in: homeFeed.playbackTracks)
    }

    // MARK: - Quick library links

    private var quickActions: some View {
        HStack(spacing: 10) {
            quickLink(
                title: "收藏",
                count: library.favorites.count,
                icon: "heart.fill",
                tint: Color(hex: "#FF6B8B")
            ) {
                app.openLibrary(.favorites)
            }

            quickLink(
                title: "最近",
                count: library.history.count,
                icon: "clock.arrow.circlepath",
                tint: Color(hex: "#8B5CF6")
            ) {
                app.openLibrary(.recent)
            }

            quickLink(
                title: "下载",
                count: downloads.items.count,
                icon: "arrow.down.circle.fill",
                tint: Color(hex: "#38BDF8")
            ) {
                app.openLibrary(.downloads)
            }
        }
    }

    private func quickLink(
        title: String,
        count: Int,
        icon: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            Haptic.light()
            action()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(tint.opacity(0.14)))

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(LXFont.caption(11, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                        .lineLimit(1)
                    Text("\(count) 首")
                        .font(LXFont.caption(10))
                        .foregroundStyle(LXPalette.textTertiary)
                        .monospacedDigit()
                        .lineLimit(1)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 58)
            .frame(maxWidth: .infinity)
            .background {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(.ultraThinMaterial)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
            }
        }
        .buttonStyle(PressableButtonStyle(scale: 0.97))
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

    // MARK: - Source status

    private var sourceStatusCard: some View {
        Button {
            Haptic.light()
            app.selectedTab = .sources
        } label: {
            HStack(spacing: 14) {
                SourceIcon(symbol: "network", tint: settings.settings.accent.primary, size: 44)

                VStack(alignment: .leading, spacing: 4) {
                    Text("音源状态")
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
        let online = registry.onlineSourceCount
        if online == 0 {
            return registry.isBuiltinSourceEnabled
                ? "当前仅内置示例音源可用 · 点击管理音源"
                : "还没有可用音源 · 点击添加音源"
        }
        if registry.isTesting { return "正在检测线路延迟…" }

        let summary = registry.healthSummary
        var parts: [String] = []
        if summary.sourceCount > 0 {
            parts.append("\(summary.sourceCount) 个 JSON 音源")
        }
        let lxCount = max(0, online - summary.sourceCount)
        if lxCount > 0 {
            parts.append("\(lxCount) 个洛雪平台")
        }
        if summary.lineCount > 0 {
            parts.append("\(summary.reachableCount)/\(summary.lineCount) 条线路可用")
        }
        if let latency = summary.averageLatencyMs, summary.reachableCount > 0 {
            parts.append("平均 \(latency) ms")
        }
        if parts.isEmpty {
            parts.append("\(online) 个音源")
        }
        return parts.joined(separator: " · ")
    }

    private var disclaimer: some View {
        Text(disclaimerText)
            .font(.system(size: 10.5, weight: .regular))
            .foregroundStyle(LXPalette.textTertiary)
            .multilineTextAlignment(.center)
            .lineSpacing(3)
            .frame(maxWidth: .infinity)
    }

    private var disclaimerText: String {
        var lines: [String] = []
        if registry.isBuiltinSourceEnabled {
            lines.append("示例曲目、歌词与封面均为原创合成内容，仅作功能演示。")
        }
        lines.append("所有线上音源均由你自行配置，请遵守当地法律与版权规定。")
        return lines.joined(separator: "\n")
    }
}

private struct HomeHeroSkeleton: View {
    @State private var pulse = false

    var body: some View {
        RoundedRectangle(cornerRadius: 32, style: .continuous)
            .fill(LXPalette.card.opacity(0.52))
            .frame(height: 356)
            .overlay {
                VStack(spacing: 10) {
                    ProgressView()
                        .tint(LXPalette.textSecondary)
                    Text("正在更新为你推荐…")
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.textSecondary)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 32, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8)
            }
            .opacity(pulse ? 0.6 : 0.95)
            .onAppear {
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
                    pulse = true
                }
            }
    }
}
