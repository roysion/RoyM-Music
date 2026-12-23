import SwiftUI

/// Navigation payload for the home category shelves. The 10 visible shelf
/// tracks travel with the route so the detail page can render immediately while
/// it reuses (or joins) the 100-track queue load.
struct HomeCategoryRoute: Hashable {
    let categoryID: String
    let title: String
    let subtitle: String?
    let seedTracks: [Track]
}

/// Full category page opened from a home category shelf's "查看全部".
///
/// The page never starts a second 100-track fetch when the queue was already
/// built by tapping a shelf card: `HomeFeedStore.fullCategoryQueue` returns the
/// memory cache, joins an in-flight request, and only searches when neither
/// exists.
struct CategoryDetailView: View {
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var player: PlaybackController
    @EnvironmentObject private var homeFeed: HomeFeedStore
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    let route: HomeCategoryRoute
    @State private var tracks: [Track]
    @State private var visibleLimit = CategoryDetailView.pageSize
    @State private var isLoading = false
    @State private var didFinishInitialLoad = false
    @State private var errorMessage: String?

    private static let pageSize = 30

    private var reduceMotion: Bool {
        systemReduceMotion || ProcessInfo.processInfo.arguments.contains("-uiTestsDisableAnimations")
    }

    init(route: HomeCategoryRoute) {
        self.route = route
        _tracks = State(initialValue: route.seedTracks)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                header

                if isLoading {
                    loadingBanner
                }

                if let errorMessage {
                    errorBanner(errorMessage)
                }

                if !tracks.isEmpty {
                    playControls
                    trackList
                    if visibleLimit < tracks.count {
                        loadMoreButton
                    }
                } else if !isLoading {
                    emptyState
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
        .scrollIndicators(.hidden)
        .background {
            AuroraBackground()
                .ignoresSafeArea()
        }
        .navigationTitle(Text(AppLocalization.string(route.title)))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .task {
            await loadQueue()
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(AppLocalization.string(route.title))
                    .font(LXFont.display(30))
                    .foregroundStyle(LXPalette.textPrimary)

                if isLoading {
                    loadingGlyph
                } else if !tracks.isEmpty {
                    CapsuleTag(
                        text: String(localized: "\(tracks.count) 首"),
                        icon: "music.note.list",
                        tint: settings.settings.accent.primary
                    )
                }
            }

            if let subtitle = route.subtitle, !subtitle.isEmpty {
                Text(AppLocalization.string(subtitle))
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
            }

            Text("完整分类歌单 · 点击任意歌曲从该处开始播放")
                .font(LXFont.caption(11))
                .foregroundStyle(LXPalette.textTertiary)
        }
        .padding(.horizontal, 20)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var loadingGlyph: some View {
        if reduceMotion {
            Image(systemName: "sparkles")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(LXPalette.textSecondary)
        } else {
            ProgressView()
                .controlSize(.small)
        }
    }

    private var loadingBanner: some View {
        HStack(spacing: 8) {
            loadingGlyph
            Text("正在准备完整分类歌单（最多 100 首）…")
                .font(LXFont.caption(12))
                .foregroundStyle(LXPalette.textSecondary)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Playback controls

    private var playControls: some View {
        HStack(spacing: 10) {
            PrimaryButton(
                title: String(localized: "播放全部 · \(tracks.count) 首"),
                icon: "play.fill",
                expand: true
            ) {
                playAll()
            }
            .accessibilityLabel("播放全部 \(tracks.count) 首歌曲")
            .accessibilityHint("从第一首开始播放完整分类歌单")

            Button {
                playShuffled()
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: "shuffle")
                        .font(.system(size: 15, weight: .semibold))
                    Text("随机")
                        .font(LXFont.caption(11, weight: .semibold))
                }
                .foregroundStyle(LXPalette.textPrimary)
                .frame(width: 66, height: 50)
                .background {
                    Capsule().fill(LXPalette.card.opacity(0.72))
                }
                .overlay {
                    Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
                }
            }
            .buttonStyle(PressableButtonStyle(scale: 0.97))
            .accessibilityLabel("随机播放分类歌单")
            .accessibilityHint("打开随机播放并播放该分类的歌曲")
        }
        .padding(.horizontal, 20)
    }

    // MARK: - Track list

    private var visibleTracks: [Track] {
        Array(tracks.prefix(visibleLimit))
    }

    private var remainingTrackCount: Int {
        max(0, tracks.count - visibleLimit)
    }

    private var trackList: some View {
        let visible = visibleTracks
        return LazyVStack(spacing: 0) {
            ForEach(Array(visible.enumerated()), id: \.element.identityKey) { index, track in
                TrackRow(
                    track: track,
                    context: tracks,
                    index: index,
                    showIndex: true
                )

                if index < visible.count - 1 {
                    Divider()
                        .padding(.leading, 82)
                        .opacity(0.35)
                }
            }
        }
        .padding(.horizontal, 20)
    }

    private var loadMoreButton: some View {
        Button {
            Haptic.light()
            let next = min(visibleLimit + Self.pageSize, tracks.count)
            if reduceMotion {
                visibleLimit = next
            } else {
                withAnimation(.easeInOut(duration: 0.2)) {
                    visibleLimit = next
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                Text("显示更多（剩余 \(remainingTrackCount) 首）")
                    .font(LXFont.caption(12, weight: .semibold))
            }
            .foregroundStyle(LXPalette.textPrimary)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(LXPalette.card.opacity(0.72))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
            }
        }
        .buttonStyle(PressableButtonStyle(scale: 0.985))
        .padding(.horizontal, 20)
        .accessibilityLabel("显示更多歌曲，剩余 \(remainingTrackCount) 首")
    }

    // MARK: - Empty / error state

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                SourceIcon(
                    symbol: "music.note.list",
                    tint: settings.settings.accent.primary,
                    size: 44
                )
                VStack(alignment: .leading, spacing: 3) {
                    Text("暂时没有可显示的分类歌曲")
                        .font(LXFont.body(15, weight: .semibold))
                        .foregroundStyle(LXPalette.textPrimary)
                    Text("当前音源没有返回该分类的歌曲，可以返回首页下拉刷新后重试。")
                        .font(LXFont.caption(12))
                        .foregroundStyle(LXPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Button {
                Task { await loadQueue() }
            } label: {
                Text("重新加载")
                    .font(LXFont.caption(12, weight: .semibold))
                    .foregroundStyle(settings.settings.accent.primary)
                    .padding(.horizontal, 14)
                    .frame(height: 38)
                    .background(Capsule().fill(settings.settings.accent.primary.opacity(0.12)))
            }
            .buttonStyle(PressableButtonStyle(scale: 0.97))
        }
        .padding(16)
        .lxGlass(radius: 24)
        .padding(.horizontal, 20)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(LXPalette.warning)
                .padding(.top, 1)

            Text(AppLocalization.string(message))
                .font(LXFont.caption(11))
                .foregroundStyle(LXPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 4)

            Button("重试") {
                Haptic.light()
                Task { await loadQueue() }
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
        .padding(.horizontal, 20)
    }

    // MARK: - Loading and playback

    private func loadQueue() async {
        guard !didFinishInitialLoad, !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        let queue = await homeFeed.fullCategoryQueue(
            for: route.categoryID,
            seedTracks: route.seedTracks,
            registry: registry
        )
        guard !Task.isCancelled else { return }
        guard let queue, !queue.isEmpty else {
            errorMessage = String(localized: "暂时无法准备完整分类歌单，请稍后重试。")
            return
        }
        tracks = queue
        visibleLimit = min(Self.pageSize, queue.count)
        didFinishInitialLoad = true
    }

    private func playAll() {
        guard let first = tracks.first else { return }
        Haptic.medium()
        player.play(first, in: tracks)
    }

    private func playShuffled() {
        guard let track = tracks.randomElement() else { return }
        Haptic.selection()
        if !player.isShuffled {
            player.toggleShuffle()
        }
        player.play(track, in: tracks)
    }
}
