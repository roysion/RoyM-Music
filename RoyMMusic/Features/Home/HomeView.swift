import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var player: PlaybackController
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var homeFeed: HomeFeedStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.isTabActive) private var isTabActive
    @ObservedObject private var lowPower = LowPowerModeMonitor.shared
    private var reduceMotion: Bool {
        systemReduceMotion || ProcessInfo.processInfo.arguments.contains("-uiTestsDisableAnimations")
    }
    /// Decorative motion also stops in Low Power Mode; Reduce Motion and the
    /// UI-test switch already cover the accessibility/test cases.
    private var reducesDecorativeMotion: Bool {
        reduceMotion || lowPower.isEnabled
    }
    @State private var showCharts = false
    /// Pushed category page. It carries the 10 shelf seeds so the page can show
    /// content immediately while it rebuilds/joins the 100-track queue.
    @State private var categoryRoute: HomeCategoryRoute?
    @State private var carouselIndex = 0
    @State private var recommendationOffset = 0
    /// The song that was playing when the current For You batch was selected.
    /// Keeping it out of newly selected batches avoids recommending the song
    /// that is already sounding.
    @State private var recommendationExcludedKey: String?

    var body: some View {
        let recommendation = makeRecommendationSnapshot()
        return NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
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

                    if let track = continueTrack {
                        continueSection(track)
                            .padding(.horizontal, 20)
                    }

                    chartsEntry
                        .padding(.horizontal, 20)

                    ForEach(homeFeed.sections) { section in
                        feedSection(section, recommendation: recommendation)
                    }

                    if let taste = personalShelfSection(recommendation) {
                        shelfSection(taste, queue: taste.tracks)
                    }

                    if homeFeed.chartShelf != nil {
                        chartRecommendationSection
                    }

                    if homeFeed.isLoadingCategories || !homeFeed.categoryShelves.isEmpty {
                        categoryRecommendationHeader
                    }

                    if homeFeed.isLoadingCategories {
                        categoryLoadingBanner
                    }

                    // Category shelves are direct children of this LazyVStack so
                    // an off-screen shelf (and its 10 cards) is not built up front.
                    ForEach(homeFeed.categoryShelves) { section in
                        categoryShelfSection(section)
                    }

                    quickActions
                        .padding(.horizontal, 20)

                    if !recentShelfTracks.isEmpty {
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
            .onAppear {
                if recommendationExcludedKey == nil {
                    recommendationExcludedKey = player.currentTrack?.identityKey
                }
            }
            .onChange(of: player.currentTrack?.identityKey) { _, newKey in
                // `currentTrack` only changes on a track switch (never on the
                // playback clock), so this stays cheap while keeping the song
                // that is sounding out of the For You batch.
                recommendationExcludedKey = newKey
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
            .navigationDestination(item: $categoryRoute) { route in
                CategoryDetailView(route: route)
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
                // A cached, light-weight palette gradient replaces the former
                // full-width 72pt Gaussian blur of the hero artwork. The blur
                // was composited behind the entire scrolling feed; this keeps
                // the same ambient color wash without a large offscreen pass.
                LinearGradient(
                    colors: ArtworkPalette.colors(for: hero.identityKey),
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                    .frame(width: proxy.size.width, height: 520)
                    .clipped()
                    .opacity(colorScheme == .light ? 0.18 : 0.32)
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
            .background(Capsule().fill(LXPalette.card.opacity(0.72)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("音源状态：\(sourcePillText)")
    }

    private var sourcePillText: String {
        if registry.onlineSourceCount == 0 {
            return registry.isBuiltinSourceEnabled
                ? String(localized: "示例音源")
                : String(localized: "无音源")
        }
        if registry.isTesting { return String(localized: "测速中") }
        let summary = registry.healthSummary
        if summary.lineCount > 0, summary.reachableCount == 0 {
            // JSON lines are the only ones with health probes. When all of them
            // are unreachable, keep the JSON-only label unless another online
            // source family (built-in LX platforms or MusicFree plugins) can
            // still serve the app.
            let availablePlatforms = registry.lxSources?.availablePlatforms.count ?? 0
            let availableMusicFree = registry.musicFreeSources?.availableSourceCount ?? 0
            let hasNonJSONSource = availablePlatforms + availableMusicFree > 0
            return hasNonJSONSource
                ? String(localized: "JSON 待测")
                : String(localized: "线路待测")
        }
        return String(localized: "\(registry.onlineSourceCount) 个音源")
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
                    .fill(LXPalette.card.opacity(0.72))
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
            .task(id: carouselTaskID) {
                // Off-screen tabs stay mounted for state preservation, but
                // must not keep waking the main thread for carousel advances.
                guard isTabActive, carouselTracks.count > 1, !reducesDecorativeMotion else { return }
                try? await Task.sleep(nanoseconds: 5_500_000_000)
                guard !Task.isCancelled, isTabActive, !reducesDecorativeMotion else { return }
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

    /// Restarts the auto-advance task when the visible page, tab activity, or
    /// low-power state changes, so toggling Low Power Mode off resumes it.
    private var carouselTaskID: Int {
        guard isTabActive else { return -1 }
        return carouselIndex * 2 + (reducesDecorativeMotion ? 1 : 0)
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
                        reducesDecorativeMotion ? nil : .easeInOut(duration: 0.25),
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
                                if ProcessInfo.processInfo.arguments.contains("-uiTestsDisableAnimations") {
                                    Image(systemName: "sparkles")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(Color.white.opacity(0.7))
                                } else {
                                    ProgressView()
                                        .tint(.white)
                                        .scaleEffect(0.78)
                                }
                            } else {
                                Image(systemName: "waveform")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(Color.white.opacity(0.7))
                            }
                        }

                        Spacer()

                        Text(
                            homeFeed.isDemoFallback
                                ? String(localized: "内置示例音源 · 离线可用")
                                : "\(AppLocalization.string(homeFeed.dailyThemeTitle)) · \(heroSourceLabel(for: track))"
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
        if homeFeed.isDemoFallback { return String(localized: "内置示例音源") }
        if let hero = homeFeed.hero, hero.identityKey == track.identityKey {
            return homeFeed.heroSourceName ?? String(localized: "RoyM音乐")
        }
        let name = registry.displayName(for: track.sourceID)
        if name == String(localized: "未知音源")
            || name == String(localized: "不可用的音源") {
            return String(localized: "RoyM音乐")
        }
        return name
    }

    private func resetHomePaging() {
        carouselIndex = 0
        recommendationOffset = 0
        recommendationExcludedKey = player.currentTrack?.identityKey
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
                return String(localized: "正在准备示例内容，下拉或稍后刷新即可。")
            }
            return String(
                localized: "添加 JSON 音源、导入洛雪 JS 音源或 MusicFree 插件后，首页会自动更新今日精选和为你推荐。"
            )
        }
        return String(
            localized: "当前音源暂时没有返回推荐内容，可以下拉刷新或去搜索页面换一个关键词。"
        )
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
                Text(AppLocalization.string(title))
                    .font(LXFont.caption(12, weight: .semibold))
            }
            .foregroundStyle(filled ? Color.white : LXPalette.textPrimary)
            .padding(.horizontal, 13)
            .frame(height: 38)
            .background {
                if filled {
                    Capsule().fill(settings.settings.accent.gradient)
                } else {
                    Capsule().fill(LXPalette.card.opacity(0.72))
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
                Text(AppLocalization.string(message))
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
    private func feedSection(
        _ section: HomeFeedSection,
        recommendation: HomeRecommendationSnapshot
    ) -> some View {
        switch section.style {
        case .feed:
            recommendationModule(section, recommendation: recommendation)
        case .shelf:
            if section.id == "home-demo" {
                recommendationModule(section, recommendation: recommendation)
            } else {
                shelfSection(section, queue: homeFeed.playbackTracks)
            }
        }
    }

    /// Renders a horizontal shelf. `queue` is the playback context for its
    /// cards: daily shelves keep the daily pool while category and taste
    /// shelves play with their own section tracks.
    private func shelfSection(
        _ section: HomeFeedSection,
        queue: [Track],
        categoryID: String? = nil,
        ranks: [String: Int]? = nil,
        headerActionTitle: String? = nil,
        headerAction: (() -> Void)? = nil
    ) -> some View {
        let isPreparingQueue = categoryID.map { homeFeed.isPreparingCategoryQueue($0) } ?? false
        return VStack(alignment: .leading, spacing: 12) {
            SectionHeader(
                title: section.title,
                subtitle: section.subtitle,
                actionTitle: headerActionTitle,
                action: headerAction
            )
                .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(section.tracks) { track in
                        Button {
                            if let categoryID {
                                playCategoryTrack(track, in: section, categoryID: categoryID)
                            } else {
                                playTrack(track, in: queue)
                            }
                        } label: {
                            shelfCard(track, rank: ranks?[track.identityKey])
                        }
                        .buttonStyle(PressableButtonStyle())
                        .disabled(isPreparingQueue)
                        .accessibilityLabel(
                            shelfCardAccessibilityLabel(
                                track,
                                section: section,
                                categoryID: categoryID,
                                rank: ranks?[track.identityKey]
                            )
                        )
                        .accessibilityValue(
                            player.currentTrack?.identityKey == track.identityKey
                                ? String(localized: "正在播放")
                                : ""
                        )
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 4)
            }
            .clipped()

            if isPreparingQueue {
                HStack(spacing: 7) {
                    if ProcessInfo.processInfo.arguments.contains("-uiTestsDisableAnimations") {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11, weight: .semibold))
                    } else {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    Text("正在准备完整歌单…")
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.textTertiary)
                }
                .padding(.horizontal, 20)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func shelfCardAccessibilityLabel(
        _ track: Track,
        section: HomeFeedSection,
        categoryID: String?,
        rank: Int?
    ) -> String {
        var parts = ["\(track.title)，\(track.artist)"]
        if categoryID != nil {
            parts.append(
                String(localized: "\(AppLocalization.string(section.title))分类")
            )
        }
        if let rank {
            parts.append(String(localized: "热歌榜第 \(rank) 名"))
        }
        parts.append(String(localized: "点击播放"))
        return parts.joined(separator: "，")
    }

    // MARK: - Personal and category shelves

    /// A shelf based on local listening history / favorites. It is rendered
    /// outside `homeFeed.sections` so it never changes the daily queue.
    private func personalShelfSection(
        _ recommendation: HomeRecommendationSnapshot
    ) -> HomeFeedSection? {
        guard !library.history.isEmpty || !library.favorites.isEmpty else { return nil }
        let tracks = personalShelfTracks(recommendation)
        guard !tracks.isEmpty else { return nil }
        return HomeFeedSection(
            id: "home-personal",
            title: "根据最近常听",
            subtitle: personalShelfSubtitle,
            tracks: tracks,
            style: .shelf
        )
    }

    private var personalShelfSubtitle: String {
        if !library.history.isEmpty, !library.favorites.isEmpty {
            return String(localized: "根据最近播放与收藏口味")
        }
        if !library.history.isEmpty {
            return String(localized: "根据最近常听的口味")
        }
        return String(localized: "根据你的收藏口味")
    }

    private func personalShelfTracks(
        _ recommendation: HomeRecommendationSnapshot
    ) -> [Track] {
        // The shelf ranks affinity without the chart boost so a chart-only
        // match cannot fill the personal shelf; the For You pool keeps its
        // chart boost from the shared snapshot.
        let profile = recommendation.personalProfile
        guard !profile.isEmpty else { return [] }
        // Do not repeat the hero, carousel, For You batch, or the song that is
        // currently playing. If that leaves nothing, fall back to the raw local
        // taste list so the shelf never silently disappears.
        let playingKey = player.currentTrack?.identityKey
        var hiddenKeys = recommendation.spotlightKeys
        if let playingKey { hiddenKeys.insert(playingKey) }

        var seen = hiddenKeys
        var result: [Track] = []
        func append(_ track: Track) {
            guard result.count < 10, seen.insert(track.identityKey).inserted else { return }
            result.append(track)
        }

        // Feed songs that match the listener's artists or exact tracks first.
        // `recommendation.pool` is already ordered by affinity.
        for track in recommendation.pool where profile.affinity(for: track) > 0 {
            append(track)
            if result.count >= 10 { break }
        }
        // Backfill with local taste so the shelf still exists when today's
        // daily search has no overlap with what the listener knows.
        for track in library.history + library.favorites where result.count < 10 {
            append(track)
        }
        if result.isEmpty {
            var relaxedSeen: Set<String> = []
            if let playingKey { relaxedSeen.insert(playingKey) }
            for track in library.history + library.favorites where result.count < 10 {
                guard relaxedSeen.insert(track.identityKey).inserted else { continue }
                result.append(track)
            }
        }
        return result
    }

    private var categoryRecommendationHeader: some View {
        SectionHeader(
            title: "分类推荐",
            subtitle: "按分类自动发现更多好歌"
        )
        .padding(.horizontal, 20)
    }

    private var categoryLoadingBanner: some View {
        HStack(spacing: 8) {
            if ProcessInfo.processInfo.arguments.contains("-uiTestsDisableAnimations") {
                Image(systemName: "sparkles")
                    .font(.system(size: 12, weight: .semibold))
            } else {
                ProgressView()
                    .controlSize(.small)
            }
            Text("正在加载更多分类推荐…")
                .font(LXFont.caption(12))
                .foregroundStyle(LXPalette.textSecondary)
        }
        .padding(.horizontal, 20)
        .accessibilityElement(children: .combine)
    }

    private func categoryShelfSection(_ section: HomeFeedSection) -> some View {
        shelfSection(
            section,
            queue: section.tracks,
            categoryID: section.categoryID,
            headerActionTitle: "查看全部",
            headerAction: { openCategory(section) }
        )
    }

    // MARK: - Continue listening

    /// Current/restored player track when there is one, otherwise the most
    /// recent history entry. The recent shelf filters this identity out so the
    /// same song is not offered twice on the same screen.
    private var continueTrack: Track? {
        if let current = player.currentTrack {
            return current
        }
        return library.history.first
    }

    private var recentShelfTracks: [Track] {
        let continueKey = continueTrack?.identityKey
        return Array(
            library.history
                .filter { $0.identityKey != continueKey }
                .prefix(8)
        )
    }

    private func continueSection(_ track: Track) -> some View {
        let isCurrent = player.currentTrack?.identityKey == track.identityKey
        let isPlaying = isCurrent && player.isPlaying
        return Button {
            continueListening()
        } label: {
            HStack(spacing: 14) {
                ZStack(alignment: .bottomTrailing) {
                    ArtworkView(track: track, size: 64, cornerRadius: 18, shadow: false)
                    Circle()
                        .fill(Color.white.opacity(0.94))
                        .frame(width: 26, height: 26)
                        .overlay {
                            if isPlaying {
                                PlayingIndicator(isPlaying: true)
                            } else {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(Color(hex: "#16161E"))
                                    .offset(x: 1)
                            }
                        }
                        .shadow(color: Color.black.opacity(0.2), radius: 5, x: 0, y: 2)
                        .padding(6)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(
                        isPlaying
                            ? String(localized: "正在播放")
                            : String(localized: "继续听")
                    )
                        .font(LXFont.caption(11, weight: .semibold))
                        .foregroundStyle(settings.settings.accent.primary)
                    Text(track.title)
                        .font(LXFont.body(15, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                        .lineLimit(1)
                    Text("\(track.artist) · \(continueSubtitle(isCurrent: isCurrent))")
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
        .accessibilityElement(children: .combine)
        .accessibilityLabel(continueAccessibilityLabel(track, isPlaying: isPlaying))
        .accessibilityHint(
            isPlaying
                ? String(localized: "打开播放器")
                : (isCurrent
                    ? String(localized: "从暂停位置继续当前播放队列")
                    : String(localized: "从最近播放开始播放"))
        )
    }

    private func continueSubtitle(isCurrent: Bool) -> String {
        guard isCurrent else {
            return String(localized: "上次播放")
        }
        if let index = player.currentIndex, player.queue.count > 1 {
            return String(localized: "播放队列 \(index + 1)/\(player.queue.count)")
        }
        return player.isRestoredSession
            ? String(localized: "上次停下的位置")
            : String(localized: "当前播放")
    }

    private func continueAccessibilityLabel(_ track: Track, isPlaying: Bool) -> String {
        let action = isPlaying
            ? String(localized: "打开播放器")
            : String(localized: "继续播放")
        return "\(action)《\(track.title)》，\(track.artist)"
    }

    private func continueListening() {
        Haptic.medium()
        if let current = player.currentTrack {
            if !player.isPlaying {
                player.togglePlayPause()
            }
            app.openPlayer()
        } else if let last = library.history.first {
            player.play(last, in: library.history)
            app.openPlayer()
        }
    }

    // MARK: - Chart shelf

    private var chartRecommendationSection: some View {
        Group {
            if let shelf = homeFeed.chartShelf {
                shelfSection(
                    shelf,
                    queue: shelf.tracks,
                    ranks: homeFeed.chartRankByKey,
                    headerActionTitle: "全部榜单",
                    headerAction: {
                        Haptic.light()
                        showCharts = true
                    }
                )
            }
        }
    }

    private func openCategory(_ section: HomeFeedSection) {
        guard let categoryID = section.categoryID else { return }
        Haptic.light()
        categoryRoute = HomeCategoryRoute(
            categoryID: categoryID,
            title: section.title,
            subtitle: section.subtitle,
            seedTracks: section.tracks
        )
    }

    private static func reasonSymbol(_ reason: String) -> String {
        switch reason {
        case "收藏过", "收藏歌手": return "heart.fill"
        case "最近常听", "常听歌手": return "clock.arrow.circlepath"
        case "新发现", "为你精选": return "sparkles"
        default: return "flame.fill"
        }
    }

    // MARK: - Recommendation module

    private static let recommendationBatchSize = 5

    /// Derives everything the For You module needs once per body evaluation:
    /// the affinity-ordered pool, the visible batch and its rotation key, the
    /// reason for each visible card, and the identities already shown
    /// elsewhere on the home page. Several pool / batch / profile passes used
    /// to run again for every card and for the personal shelf in one render.
    private func makeRecommendationSnapshot() -> HomeRecommendationSnapshot {
        let history = library.history
        let favorites = library.favorites
        let chartRanks = homeFeed.chartRankByKey
        let profile = HomeTasteProfile(
            history: history,
            favorites: favorites,
            chartRanks: chartRanks
        )
        let personalProfile = HomeTasteProfile(history: history, favorites: favorites)
        let carouselKeys = Set(carouselTracks.map(\.identityKey))
        let base = homeFeed.playbackTracks.filter {
            !carouselKeys.contains($0.identityKey)
        }
        let pool = HomeRecommendationRanking.ordered(base, profile: profile)
        let batch = HomeRecommendationPlanner.batch(
            in: pool,
            startingAt: recommendationOffset,
            batchSize: Self.recommendationBatchSize,
            excluding: recommendationExcludedKey
        )
        let batchKeys = Set(batch.map(\.identityKey))
        let canRotate = HomeRecommendationPlanner.nextStart(
            in: pool,
            after: recommendationOffset,
            batchSize: Self.recommendationBatchSize,
            currentKeys: batchKeys,
            excluding: player.currentTrack?.identityKey
        ) != nil
        let reasonsByKey = recommendationReasons(for: batch, profile: profile)
        return HomeRecommendationSnapshot(
            pool: pool,
            batch: batch,
            batchKey: batch.map(\.identityKey).joined(separator: "|"),
            canRotate: canRotate,
            personalProfile: personalProfile,
            reasonsByKey: reasonsByKey,
            spotlightKeys: carouselKeys.union(batchKeys)
        )
    }

    /// Personal taste first, then the reason recorded by the store for the
    /// hot/new pools, then a reason inferred from the section the song came
    /// from. The final fallback must never be empty or misleading.
    private func recommendationReasons(
        for batch: [Track],
        profile: HomeTasteProfile
    ) -> [String: String] {
        guard !batch.isEmpty else { return [:] }
        var fallbackByKey = homeFeed.recommendationReasons
        for section in homeFeed.sections {
            let reason: String
            switch section.id {
            case "home-feed": reason = "今日热门"
            case "home-new": reason = "新发现"
            default: continue
            }
            for track in section.tracks where fallbackByKey[track.identityKey] == nil {
                fallbackByKey[track.identityKey] = reason
            }
        }
        var reasons: [String: String] = [:]
        for track in batch {
            let fallback = fallbackByKey[track.identityKey] ?? "为你精选"
            reasons[track.identityKey] = profile.reason(for: track, fallback: fallback)
        }
        return reasons
    }

    private func rotateRecommendations(_ recommendation: HomeRecommendationSnapshot) {
        let pool = recommendation.pool
        let oldKeys = Set(recommendation.batch.map(\.identityKey))
        let playingKey = player.currentTrack?.identityKey
        guard let nextStart = HomeRecommendationPlanner.nextStart(
            in: pool,
            after: recommendationOffset,
            batchSize: Self.recommendationBatchSize,
            currentKeys: oldKeys,
            excluding: playingKey
        ) else { return }
        let newBatch = HomeRecommendationPlanner.batch(
            in: pool,
            startingAt: nextStart,
            batchSize: Self.recommendationBatchSize,
            excluding: playingKey
        )
        guard let first = newBatch.first else { return }

        Haptic.selection()
        if reduceMotion {
            recommendationOffset = nextStart
            recommendationExcludedKey = playingKey
        } else {
            withAnimation(.easeInOut(duration: 0.24)) {
                recommendationOffset = nextStart
                recommendationExcludedKey = playingKey
            }
        }

        if let playingKey, oldKeys.contains(playingKey) {
            // The old batch was playing. Rotate the UI *and* replace the queue
            // right away so the previous song cannot keep sounding.
            Haptic.medium()
            player.play(first, in: newBatch)
        } else {
            // Unrelated music (or nothing) is playing: only rotate and confirm.
            app.showToast(String(localized: "已换一批"), icon: "arrow.triangle.2.circlepath")
        }
    }

    @ViewBuilder
    private func recommendationModule(
        _ section: HomeFeedSection,
        recommendation: HomeRecommendationSnapshot
    ) -> some View {
        let batch = recommendation.batch
        VStack(alignment: .leading, spacing: 12) {
            recommendationHeader(section, recommendation: recommendation)
                .padding(.horizontal, 20)

            if !batch.isEmpty {
                VStack(spacing: 12) {
                    if let featured = batch.first {
                        recommendationFeatureCard(
                            featured,
                            reason: recommendation.reason(for: featured)
                        )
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
                                recommendationCard(
                                    track,
                                    reason: recommendation.reason(for: track)
                                )
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .id(recommendation.batchKey)
                .transition(.opacity)
            } else {
                Text("今日热门已展示在上方轮播中，下拉刷新获取更多推荐")
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textTertiary)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 2)
            }
        }
    }

    private func recommendationHeader(
        _ section: HomeFeedSection,
        recommendation: HomeRecommendationSnapshot
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(AppLocalization.string(section.title))
                        .font(LXFont.title(21))
                        .foregroundStyle(LXPalette.textPrimary)
                    CapsuleTag(
                        text: homeFeed.isDemoFallback ? "示例推荐" : "每日推荐",
                        icon: "sparkles",
                        tint: settings.settings.accent.primary
                    )
                }
                if let subtitle = section.subtitle {
                    Text(AppLocalization.string(subtitle))
                        .font(LXFont.caption(12))
                        .foregroundStyle(LXPalette.textTertiary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if recommendation.canRotate {
                Button {
                    rotateRecommendations(recommendation)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 10, weight: .bold))
                        Text("换一批")
                            .font(LXFont.caption(12, weight: .semibold))
                    }
                    .foregroundStyle(settings.settings.accent.primary)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .background(Capsule().fill(settings.settings.accent.primary.opacity(0.12)))
                    .overlay {
                        Capsule().strokeBorder(
                            settings.settings.accent.primary.opacity(0.22),
                            lineWidth: 0.8
                        )
                    }
                    // Visual capsule stays compact, but the whole 44pt label is
                    // a separate hit target in the header (never inside a card).
                    .frame(minWidth: 80, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableButtonStyle(scale: 0.96))
                .zIndex(1)
                .accessibilityLabel("换一批为你推荐")
                .accessibilityHint("换一组推荐；若正在播放旧推荐，会立即切到新推荐的第一首")
            }
        }
    }

    private func recommendationFeatureCard(_ track: Track, reason: String) -> some View {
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

                    RecommendationReasonTag(text: reason, icon: Self.reasonSymbol(reason))
                        .padding(.bottom, 7)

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
        .accessibilityLabel(
            String(
                localized: "为你推荐主打：\(track.title)，\(track.artist)，推荐理由：\(AppLocalization.string(reason))，点击播放"
            )
        )
        .accessibilityValue(isActive ? String(localized: "正在播放") : "")
    }

    private func recommendationCard(_ track: Track, reason: String) -> some View {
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
                .overlay(alignment: .topLeading) {
                    RecommendationReasonTag(text: reason, icon: Self.reasonSymbol(reason))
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
                    .fill(LXPalette.card.opacity(0.72))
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
        .accessibilityLabel(
            String(
                localized: "\(track.title)，\(track.artist)，推荐理由：\(AppLocalization.string(reason))，点击播放"
            )
        )
        .accessibilityValue(isActive ? String(localized: "正在播放") : "")
    }

    private func shelfCard(_ track: Track, rank: Int? = nil) -> some View {
        let isActive = player.currentTrack?.identityKey == track.identityKey
        return VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                ArtworkView(track: track, size: 152, cornerRadius: 24, shadow: false)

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
            .overlay(alignment: .topLeading) {
                if let rank {
                    RecommendationReasonTag(text: "Top \(rank)", icon: "flame.fill")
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
        .frame(width: 152, alignment: .leading)
    }

    private func playTrack(_ track: Track, in context: [Track]? = nil) {
        Haptic.light()
        player.play(track, in: context ?? homeFeed.playbackTracks)
    }

    /// Category cards first load a full (~100 track) queue for their category,
    /// then start the tapped song at its visible shelf position. While the load
    /// runs the shelf shows a subtle spinner and its cards are disabled.
    private func playCategoryTrack(
        _ track: Track,
        in section: HomeFeedSection,
        categoryID: String
    ) {
        guard !homeFeed.isPreparingCategoryQueue(categoryID) else { return }
        Haptic.light()
        Task {
            guard let queue = await homeFeed.prepareFullCategoryQueue(
                for: categoryID,
                seedTracks: section.tracks,
                registry: registry
            ) else { return }
            player.play(track, in: queue)
        }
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

            HomeDownloadQuickLink {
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
        HomeQuickLinkButton(
            title: title,
            count: count,
            icon: icon,
            tint: tint,
            action: action
        )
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
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(recentShelfTracks) { track in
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
            .clipped()
        }
    }

    private func recentCard(_ track: Track) -> some View {
        let isActive = player.currentTrack?.identityKey == track.identityKey
        return VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                ArtworkView(track: track, size: 142, cornerRadius: 22, shadow: false)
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
                ? String(localized: "当前仅内置示例音源可用 · 点击管理音源")
                : String(localized: "还没有可用音源 · 点击添加音源")
        }
        if registry.isTesting { return String(localized: "正在检测线路延迟…") }

        let summary = registry.healthSummary
        var parts: [String] = []
        if summary.sourceCount > 0 {
            parts.append(String(localized: "\(summary.sourceCount) 个 JSON 音源"))
        }
        let lxCount = max(0, online - summary.sourceCount)
        if lxCount > 0 {
            parts.append(String(localized: "\(lxCount) 个洛雪平台"))
        }
        if summary.lineCount > 0 {
            parts.append(
                String(localized: "\(summary.reachableCount)/\(summary.lineCount) 条线路可用")
            )
        }
        if let latency = summary.averageLatencyMs, summary.reachableCount > 0 {
            parts.append(String(localized: "平均 \(latency) ms"))
        }
        if parts.isEmpty {
            parts.append(String(localized: "\(online) 个音源"))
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
            lines.append(
                String(localized: "示例曲目、歌词与封面均为原创合成内容，仅作功能演示。")
            )
        }
        lines.append(
            String(localized: "所有线上音源均由你自行配置，请遵守当地法律与版权规定。")
        )
        return lines.joined(separator: "\n")
    }
}

/// A small "why this song" capsule used on For You cards.
private struct RecommendationReasonTag: View {
    let text: String
    let icon: String

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 8, weight: .bold))
            Text(AppLocalization.string(text))
                .font(LXFont.caption(9, weight: .bold))
                .lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color.black.opacity(0.42)))
        .overlay {
            Capsule().strokeBorder(Color.white.opacity(0.20), lineWidth: 0.6)
        }
        .accessibilityLabel(
            String(localized: "推荐理由：\(AppLocalization.string(text))")
        )
    }
}

/// One render's worth of For You / personal-shelf inputs. Built once in
/// `HomeView.body` so the pool, batch, reasons and "already shown" key set are
/// not recomputed by each card, the header button and the personal shelf.
private struct HomeRecommendationSnapshot {
    let pool: [Track]
    let batch: [Track]
    let batchKey: String
    let canRotate: Bool
    /// Taste profile for the personal shelf, without the chart-only boost.
    let personalProfile: HomeTasteProfile
    let reasonsByKey: [String: String]
    /// Identities already shown in the carousel or the current For You batch.
    let spotlightKeys: Set<String>

    func reason(for track: Track) -> String {
        reasonsByKey[track.identityKey] ?? "为你精选"
    }
}

/// Local taste signals derived from listening history, favorites, and the
/// shared hot chart. Only identity keys, chart ranks, and normalized artist
/// names are kept, so scoring stays cheap and deterministic for every render.
private struct HomeTasteProfile {
    private let historyRank: [String: Int]
    private let favoriteKeys: Set<String>
    private let historyArtists: Set<String>
    private let favoriteArtists: Set<String>
    private let chartRanks: [String: Int]

    init(history: [Track], favorites: [Track], chartRanks: [String: Int] = [:]) {
        var rank: [String: Int] = [:]
        var artists: Set<String> = []
        for (index, track) in history.enumerated() {
            if rank[track.identityKey] == nil { rank[track.identityKey] = index }
            let artist = Self.normalizedArtist(track.artist)
            if !artist.isEmpty { artists.insert(artist) }
        }
        var favArtists: Set<String> = []
        for track in favorites {
            let artist = Self.normalizedArtist(track.artist)
            if !artist.isEmpty { favArtists.insert(artist) }
        }
        historyRank = rank
        historyArtists = artists
        favoriteKeys = Set(favorites.map(\.identityKey))
        favoriteArtists = favArtists
        self.chartRanks = chartRanks
    }

    var isEmpty: Bool {
        historyRank.isEmpty && favoriteKeys.isEmpty && chartRanks.isEmpty
    }

    func affinity(for track: Track) -> Int {
        var score = 0
        let key = track.identityKey
        if favoriteKeys.contains(key) { score += 100 }
        if let index = historyRank[key] { score += 80 + max(0, 20 - index) }
        let artist = Self.normalizedArtist(track.artist)
        if !artist.isEmpty {
            if favoriteArtists.contains(artist) { score += 35 }
            if historyArtists.contains(artist) { score += 25 }
        }
        if let chartRank = chartRanks[key] {
            // A chart-backed song gets a modest boost; taste signals above
            // remain stronger so a chart hit cannot entirely replace the
            // listener's own history.
            score += max(0, 31 - min(chartRank, 31))
        }
        return score
    }

    func reason(for track: Track, fallback: String) -> String {
        let artist = Self.normalizedArtist(track.artist)
        if favoriteKeys.contains(track.identityKey) { return "收藏过" }
        if historyRank[track.identityKey] != nil { return "最近常听" }
        if !artist.isEmpty, favoriteArtists.contains(artist) { return "收藏歌手" }
        if !artist.isEmpty, historyArtists.contains(artist) { return "常听歌手" }
        if chartRanks[track.identityKey] != nil { return "热歌榜" }
        let trimmed = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "为你精选" : trimmed
    }

    private static func normalizedArtist(_ artist: String) -> String {
        artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

private enum HomeRecommendationRanking {
    static func ordered(
        _ tracks: [Track],
        profile: HomeTasteProfile
    ) -> [Track] {
        guard !profile.isEmpty else { return tracks }
        return tracks.enumerated().sorted { lhs, rhs in
            let left = profile.affinity(for: lhs.element)
            let right = profile.affinity(for: rhs.element)
            if left == right { return lhs.offset < rhs.offset }
            return left > right
        }.map(\.element)
    }
}

/// Deterministic, network-free rotation for the For You batch. Rotation walks
/// the sorted pool by one batch at a time, prefers a batch that does not
/// overlap the visible one, and never picks the song that is currently playing.
private enum HomeRecommendationPlanner {
    static func batch(
        in pool: [Track],
        startingAt start: Int,
        batchSize: Int,
        excluding excludedKey: String?
    ) -> [Track] {
        let count = pool.count
        guard count > 0, batchSize > 0 else { return [] }
        let wanted = min(batchSize, count)
        var result: [Track] = []
        var index = ((start % count) + count) % count
        var scanned = 0
        while result.count < wanted, scanned < count {
            let track = pool[index]
            if track.identityKey != excludedKey {
                result.append(track)
            }
            index += 1
            if index >= count { index = 0 }
            scanned += 1
        }
        return result
    }

    static func nextStart(
        in pool: [Track],
        after start: Int,
        batchSize: Int,
        currentKeys: Set<String>,
        excluding excludedKey: String?
    ) -> Int? {
        let count = pool.count
        guard count > batchSize, batchSize > 0 else { return nil }
        let normalized = ((start % count) + count) % count
        // Prefer the natural "next batch" offsets first, but consider every
        // offset when looking for a fully disjoint batch.
        let deltas = Array(batchSize...count) + Array(1..<batchSize)

        func candidate(at delta: Int) -> Int {
            let candidate = (normalized + delta) % count
            return candidate
        }

        func keys(at candidate: Int) -> Set<String> {
            Set(
                batch(
                    in: pool,
                    startingAt: candidate,
                    batchSize: batchSize,
                    excluding: excludedKey
                ).map(\.identityKey)
            )
        }

        // First pass: the strongest guarantee, no overlap with the visible batch.
        for delta in deltas {
            let offset = candidate(at: delta)
            let candidateKeys = keys(at: offset)
            if !candidateKeys.isEmpty, candidateKeys.isDisjoint(with: currentKeys) {
                return offset
            }
        }
        // Second pass: any batch that is visibly different from the current one.
        for delta in deltas {
            let offset = candidate(at: delta)
            let candidateKeys = keys(at: offset)
            if !candidateKeys.isEmpty, candidateKeys != currentKeys {
                return offset
            }
        }
        return nil
    }
}

/// Shared quick-link chip. Kept as its own view so the download chip can be
/// the only place that observes `DownloadManager` and its transfer progress.
private struct HomeQuickLinkButton: View {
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
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(tint.opacity(0.14)))

                VStack(alignment: .leading, spacing: 2) {
                    Text(AppLocalization.string(title))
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
                    .fill(LXPalette.card.opacity(0.72))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
            }
        }
        .buttonStyle(PressableButtonStyle(scale: 0.97))
    }
}

/// Observes only the download count so transfer progress ticks no longer
/// invalidate the whole Home screen. This leaf re-renders on its own.
private struct HomeDownloadQuickLink: View {
    @EnvironmentObject private var downloads: DownloadManager
    let action: () -> Void

    var body: some View {
        HomeQuickLinkButton(
            title: "下载",
            count: downloads.items.count,
            icon: "arrow.down.circle.fill",
            tint: Color(hex: "#38BDF8"),
            action: action
        )
    }
}

private struct HomeHeroSkeleton: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 32, style: .continuous)
            .fill(LXPalette.card.opacity(0.52))
            .frame(height: 356)
            .overlay {
                VStack(spacing: 10) {
                    if ProcessInfo.processInfo.arguments.contains("-uiTestsDisableAnimations") {
                        Image(systemName: "sparkles")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(LXPalette.textSecondary)
                    } else {
                        ProgressView()
                            .tint(LXPalette.textSecondary)
                    }
                    Text("正在更新为你推荐…")
                        .font(LXFont.caption(11))
                        .foregroundStyle(LXPalette.textSecondary)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 32, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8)
            }
            .lxDecorativePulse(lowOpacity: 0.6, highOpacity: 0.95, duration: 1.1)
    }
}
