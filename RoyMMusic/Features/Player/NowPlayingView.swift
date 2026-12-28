import SwiftUI
import Combine
import Foundation

struct NowPlayingView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool {
        systemReduceMotion || ProcessInfo.processInfo.arguments.contains("-uiTestsDisableAnimations")
    }
    /// UI-test-only hooks. They never change playback logic; they only replace
    /// indeterminate and clock-driven UI that would keep XCUITest from reaching
    /// an idle state on the simulator.
    private var suppressIndeterminateProgress: Bool {
        ProcessInfo.processInfo.arguments.contains("-uiTestsDisableIndeterminateProgress")
    }
    private var freezePlaybackClockUI: Bool {
        ProcessInfo.processInfo.arguments.contains("-uiTestsFreezePlaybackClockUI")
    }
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var player: PlaybackController
    @EnvironmentObject private var registry: SourceRegistry
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var lyricsService: LyricsService

    @State private var showLyrics = false
    @State private var showQueue = false
    @State private var showPlaylistPicker = false
    @State private var parsedLyrics: ParsedLyrics?
    @State private var isLoadingLyrics = false

    // Center-card drag state (vertical track change).
    @State private var centerDragAxis: CenterDragAxis?
    @State private var cardDragOffset: CGFloat = 0
    @State private var cardDragProgress: CGFloat = 0
    @State private var cardDragDirection: PlayerCardDirection?
    @State private var didCrossCardThreshold = false

    // Whole-player swipe-back / swipe-down-to-dismiss state.
    @State private var edgeDragOffset: CGFloat = 0
    @State private var edgeDragProgress: CGFloat = 0
    @State private var didCrossEdgeThreshold = false
    @State private var topBarDragOffset: CGFloat = 0
    @State private var topBarDragProgress: CGFloat = 0
    @State private var didCrossTopBarThreshold = false
    @State private var isDismissing = false
    @State private var isEdgePanActive = false

    // Direction-aware card transition. Defaults to `.next` so automatic
    // advances (track end, crossfade, remote next) slide in the expected way.
    @State private var cardTransitionDirection: PlayerCardDirection = .next
    @State private var pendingCardDirection: PendingCardDirection?
    @State private var lastObservedTrackID: String?
    @State private var lastObservedIndex: Int?

    var body: some View {
        ZStack {
            if let track = player.currentTrack {
                PlayerBackdrop(
                    track: track,
                    accent: settings.settings.accent
                )
                .equatable()

                GeometryReader { proxy in
                    playerLayout(track: track, size: proxy.size)
                }
            } else {
                unavailableView
            }
        }
        .offset(x: edgeDragOffset, y: topBarDragOffset)
        .scaleEffect(dismissScale)
        .opacity(dismissOpacity)
        .preferredColorScheme(.dark)
        .modifier(
            EdgeSwipeBack(
                isEnabled: settings.settings.playerEdgeSwipeBackEnabled,
                onChanged: { translation, progress in
                    handleEdgePanChanged(translation: translation, progress: progress)
                },
                onEnded: { shouldDismiss in
                    handleEdgePanEnded(shouldDismiss: shouldDismiss)
                }
            )
        )
        .task(id: lyricsTaskKey) {
            await loadLyricsIfNeeded()
        }
        .onReceive(player.$currentTrack) { track in
            updateCardDirection(for: track)
        }
        .onChange(of: player.currentTrack?.id) { _, _ in
            centerDragAxis = nil
            resetCardDrag()
            parsedLyrics = nil
            isLoadingLyrics = true
        }
        .sheet(isPresented: $showQueue) {
            QueueView()
        }
        .sheet(isPresented: $showPlaylistPicker) {
            if let track = player.currentTrack {
                AddToPlaylistSheet(track: track)
            }
        }
    }

    private var unavailableView: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "music.note")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.4))
                Text("暂无正在播放的歌曲")
                    .font(LXFont.title(20))
                    .foregroundStyle(.white)
                Button {
                    dismiss()
                } label: {
                    Text("关闭")
                        .font(LXFont.body(14, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 22)
                        .frame(height: 44)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))
                }
                .buttonStyle(PressableButtonStyle())
            }
        }
    }

    // MARK: - Layout

    private func playerLayout(track: Track, size: CGSize) -> some View {
        let bottomReserve: CGFloat = 196
        let centerBudget = max(190, size.height - 40 - bottomReserve - 28)
        let artSize = min(size.width - 48, max(140, centerBudget - 118))
        let lyricHeight = max(190, centerBudget - 6)

        return VStack(spacing: 0) {
            topBar(track)

            centerStage(track: track, artSize: artSize, lyricHeight: lyricHeight)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            bottomControls(track)
        }
        .padding(.horizontal, 24)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .frame(width: size.width, height: size.height, alignment: .top)
    }

    /// The only part of the player that moves for a track change. The top bar
    /// and bottom controls stay put, so the transport row never bounces.
    private func centerStage(track: Track, artSize: CGFloat, lyricHeight: CGFloat) -> some View {
        ZStack(alignment: .top) {
            if !showLyrics,
               let peek = verticalPeekTrack,
               cardDragProgress > 0.01 {
                verticalPeekCard(peek, artSize: artSize)
                    .scaleEffect(0.93)
                    .offset(y: peekOffset)
                    .opacity(Double(min(1, cardDragProgress * 1.6)))
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            Group {
                if showLyrics {
                    lyricsStage(track: track, lyricHeight: lyricHeight)
                } else {
                    coverStage(track: track, artSize: artSize)
                }
            }
            .id(track.id)
            .transition(cardTransition)
            .offset(y: cardDragOffset)
            .scaleEffect(cardDragScale)
            .opacity(cardDragOpacity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
        .contentShape(Rectangle())
        .simultaneousGesture(centerDragGesture)
        .animation(reduceMotion ? nil : cardTransitionAnimation, value: track.id)
    }

    private func coverStage(track: Track, artSize: CGFloat) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 4)

            artwork(track, size: artSize)

            Spacer(minLength: 12)

            titleSection(track)

            Spacer(minLength: 8)
        }
    }

    private func lyricsStage(track: Track, lyricHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            LyricsPane(
                lyrics: parsedLyrics,
                isLoading: isLoadingLyrics,
                showTranslation: settings.settings.showTranslation,
                onSeek: { time in
                    player.seek(to: time)
                },
                onReturn: {
                    dismissLyrics()
                }
            )
            .id("\(track.id)-\(showLyrics)")
            .frame(height: lyricHeight)
            .padding(.top, 6)

            Spacer(minLength: 6)
        }
    }

    private func verticalPeekCard(_ track: Track, artSize: CGFloat) -> some View {
        ArtworkView(track: track, size: artSize, cornerRadius: 28, shadow: true)
            .accessibilityHidden(true)
    }

    private var peekOffset: CGFloat {
        guard let direction = cardDragDirection else { return 0 }
        let distance = 18 + min(cardDragProgress, 1) * 12
        return direction == .next ? distance : -distance
    }

    private var verticalPeekTrack: Track? {
        guard let direction = cardDragDirection,
              let index = player.currentIndex,
              player.queue.indices.contains(index),
              player.queue.count > 1 else {
            return nil
        }
        let target = direction == .next ? index + 1 : index - 1
        if player.queue.indices.contains(target) {
            return player.queue[target]
        }
        guard player.repeatMode == .all else { return nil }
        return direction == .next ? player.queue.first : player.queue.last
    }

    private var cardDragScale: CGFloat {
        guard !reduceMotion else { return 1 }
        return 1 - 0.05 * min(cardDragProgress, 1)
    }

    private var cardDragOpacity: CGFloat {
        guard !reduceMotion else { return 1 }
        return 1 - 0.28 * min(cardDragProgress, 1)
    }

    private var cardTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        let incoming: Edge = cardTransitionDirection == .next ? .bottom : .top
        let outgoing: Edge = cardTransitionDirection == .next ? .top : .bottom
        return .asymmetric(
            insertion: .move(edge: incoming)
                .combined(with: .opacity)
                .combined(with: .scale(scale: 0.94)),
            removal: .move(edge: outgoing)
                .combined(with: .opacity)
                .combined(with: .scale(scale: 0.94))
        )
    }

    private var cardTransitionAnimation: Animation {
        .spring(response: 0.38, dampingFraction: 0.86)
    }

    private var dismissAmount: CGFloat {
        max(edgeDragProgress, topBarDragProgress)
    }

    private var dismissScale: CGFloat {
        guard !reduceMotion else { return 1 }
        return 1 - 0.04 * min(dismissAmount, 1)
    }

    private var dismissOpacity: CGFloat {
        guard !reduceMotion else { return 1 }
        return 1 - 0.18 * min(dismissAmount, 1)
    }

    // MARK: - Gestures

    private var centerDragGesture: some Gesture {
        // The left-edge helper owns drags that begin in the edge strip, so
        // read the start location in the same screen coordinates it uses.
        DragGesture(
            minimumDistance: PlayerGestureMetrics.minimumDragDistance,
            coordinateSpace: .global
        )
            .onChanged { value in
                handleCenterDragChanged(value)
            }
            .onEnded { value in
                handleCenterDragEnded(value)
            }
    }

    private func handleCenterDragChanged(_ value: DragGesture.Value) {
        guard !isDismissing, !isEdgePanActive,
              !PlayerGestureMetrics.isLeftEdgeStart(value.startLocation.x) else { return }

        if centerDragAxis == nil {
            let translation = value.translation
            let horizontal = abs(translation.width)
            let vertical = abs(translation.height)
            guard horizontal > 0 || vertical > 0 else { return }

            let verticalAllowed = !showLyrics && settings.settings.playerVerticalSwipeEnabled
            let horizontalAllowed = settings.settings.playerEdgeSwipeBackEnabled
                && translation.width > 0

            if vertical > horizontal * 1.2 {
                guard verticalAllowed else { return }
                centerDragAxis = .vertical
            } else if horizontal > vertical * 1.2 {
                guard horizontalAllowed else { return }
                centerDragAxis = .horizontal
            } else {
                return
            }
        }

        guard let axis = centerDragAxis else { return }

        switch axis {
        case .vertical:
            guard !showLyrics, settings.settings.playerVerticalSwipeEnabled else {
                resetCardDrag()
                centerDragAxis = nil
                return
            }
            let vertical = value.translation.height
            cardDragOffset = max(
                -PlayerGestureMetrics.maxCardDrag,
                min(PlayerGestureMetrics.maxCardDrag, vertical)
            )
            cardDragProgress = min(1, abs(vertical) / PlayerGestureMetrics.verticalCommitDistance)
            cardDragDirection = vertical < 0 ? .next : .previous
            if cardDragProgress >= 1, !didCrossCardThreshold {
                didCrossCardThreshold = true
                Haptic.selection()
            }

        case .horizontal:
            guard settings.settings.playerEdgeSwipeBackEnabled else {
                resetEdgeDrag()
                centerDragAxis = nil
                return
            }
            let horizontal = max(0, value.translation.width)
            edgeDragOffset = horizontal
            edgeDragProgress = min(1, horizontal / PlayerGestureMetrics.horizontalCommitDistance)
            if edgeDragProgress >= 1, !didCrossEdgeThreshold {
                didCrossEdgeThreshold = true
                Haptic.selection()
            }
        }
    }

    private func handleCenterDragEnded(_ value: DragGesture.Value) {
        guard !PlayerGestureMetrics.isLeftEdgeStart(value.startLocation.x) else { return }
        let axis = centerDragAxis
        centerDragAxis = nil
        defer {
            didCrossCardThreshold = false
            didCrossEdgeThreshold = false
        }
        guard !isDismissing else {
            resetCardDrag()
            resetEdgeDrag()
            return
        }

        switch axis {
        case .vertical:
            let translation = value.translation
            let vertical = translation.height
            let horizontal = abs(translation.width)
            let direction: PlayerCardDirection = vertical < 0 ? .next : .previous
            let predicted = abs(value.predictedEndTranslation.height)
            let isVertical = abs(vertical) >= horizontal * 1.15
            let commit = !showLyrics
                && settings.settings.playerVerticalSwipeEnabled
                && isVertical
                && (
                    abs(vertical) >= PlayerGestureMetrics.verticalCommitDistance
                    || (
                        predicted >= PlayerGestureMetrics.verticalFlickDistance
                        && abs(vertical) >= PlayerGestureMetrics.minimumCommitDistance
                    )
                )

            if commit {
                resetCardDrag()
                Haptic.light()
                requestCardTransition(direction) {
                    if direction == .next {
                        player.next()
                    } else {
                        player.previous()
                    }
                }
            } else if reduceMotion {
                resetCardDrag()
            } else {
                withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                    resetCardDrag()
                }
            }

        case .horizontal:
            let translation = value.translation
            let horizontal = max(0, translation.width)
            let vertical = abs(translation.height)
            let predicted = value.predictedEndTranslation.width
            let commit = settings.settings.playerEdgeSwipeBackEnabled
                && horizontal >= vertical * 1.15
                && (
                    horizontal >= PlayerGestureMetrics.horizontalCommitDistance
                    || (
                        predicted >= PlayerGestureMetrics.horizontalFlickDistance
                        && horizontal >= PlayerGestureMetrics.minimumCommitDistance
                    )
                )
            if commit {
                finishDismissal(horizontal: true)
            } else {
                springBackEdgeDrag()
            }

        case .none:
            resetCardDrag()
            if !isEdgePanActive {
                springBackEdgeDrag()
            }
        }
    }

    // MARK: - Swipe-back and swipe-down-to-dismiss

    private func handleEdgePanChanged(translation: CGFloat, progress: CGFloat) {
        guard settings.settings.playerEdgeSwipeBackEnabled, !isDismissing else { return }
        isEdgePanActive = true
        let offset = max(0, translation)
        edgeDragOffset = offset
        edgeDragProgress = min(1, max(0, progress))
        if edgeDragProgress >= 1, !didCrossEdgeThreshold {
            didCrossEdgeThreshold = true
            Haptic.selection()
        }
    }

    private func handleEdgePanEnded(shouldDismiss: Bool) {
        isEdgePanActive = false
        didCrossEdgeThreshold = false
        guard !isDismissing else { return }
        if shouldDismiss {
            finishDismissal(horizontal: true)
        } else {
            springBackEdgeDrag()
        }
    }

    private var swipeDownDismissGesture: some Gesture {
        DragGesture(minimumDistance: 20)
            .onChanged { value in
                guard settings.settings.playerSwipeDownToDismissEnabled, !isDismissing else { return }
                let translation = value.translation
                guard translation.height > 0,
                      translation.height > abs(translation.width) * 1.2 else {
                    return
                }
                topBarDragOffset = translation.height
                topBarDragProgress = min(
                    1,
                    translation.height / PlayerGestureMetrics.dismissVerticalCommitDistance
                )
                if topBarDragProgress >= 1, !didCrossTopBarThreshold {
                    didCrossTopBarThreshold = true
                    Haptic.selection()
                }
            }
            .onEnded { value in
                didCrossTopBarThreshold = false
                guard settings.settings.playerSwipeDownToDismissEnabled, !isDismissing else { return }
                let translation = value.translation
                let predicted = value.predictedEndTranslation.height
                let isVertical = translation.height > abs(translation.width) * 1.15
                let commit = isVertical
                    && translation.height > 0
                    && (
                        translation.height >= PlayerGestureMetrics.dismissVerticalCommitDistance
                        || (
                            predicted >= PlayerGestureMetrics.dismissVerticalFlickDistance
                            && translation.height >= PlayerGestureMetrics.minimumCommitDistance
                        )
                    )
                if commit {
                    finishDismissal(horizontal: false)
                } else if reduceMotion {
                    resetTopBarDrag()
                } else {
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                        resetTopBarDrag()
                    }
                }
            }
    }

    private func finishDismissal(horizontal: Bool) {
        guard !isDismissing else { return }
        isDismissing = true
        centerDragAxis = nil
        Haptic.light()
        if reduceMotion {
            dismiss()
            return
        }
        withAnimation(.easeIn(duration: 0.2)) {
            if horizontal {
                edgeDragOffset = 900
                edgeDragProgress = 1
            } else {
                topBarDragOffset = 900
                topBarDragProgress = 1
            }
        } completion: {
            dismiss()
        }
    }

    private func springBackEdgeDrag() {
        if reduceMotion {
            resetEdgeDrag()
        } else {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                resetEdgeDrag()
            }
        }
    }

    private func resetEdgeDrag() {
        edgeDragOffset = 0
        edgeDragProgress = 0
        didCrossEdgeThreshold = false
    }

    private func resetTopBarDrag() {
        topBarDragOffset = 0
        topBarDragProgress = 0
        didCrossTopBarThreshold = false
    }

    private func resetCardDrag() {
        cardDragOffset = 0
        cardDragProgress = 0
        cardDragDirection = nil
        didCrossCardThreshold = false
    }

    // MARK: - Track transition direction

    /// Requests a direction for the next card change. Any UI-initiated
    /// previous/next goes through here so the transition knows which way to
    /// slide even when the queue wraps or the track changes asynchronously.
    private func requestCardTransition(_ direction: PlayerCardDirection, action: () -> Void) {
        let trackID = player.currentTrack?.id
        pendingCardDirection = PendingCardDirection(direction: direction, issuedAt: Date())
        cardTransitionDirection = direction
        action()
        if player.currentTrack?.id == trackID {
            // No track change happened (e.g. "previous" restarted the current
            // song because it was more than three seconds in). Clear the
            // pending direction so the next automatic advance defaults to next.
            pendingCardDirection = nil
            cardTransitionDirection = .next
        }
    }

    private func goToNextTrack() {
        requestCardTransition(.next) {
            player.next()
        }
    }

    private func goToPreviousTrack() {
        requestCardTransition(.previous) {
            player.previous()
        }
    }

    private func updateCardDirection(for track: Track?) {
        guard let track else {
            lastObservedTrackID = nil
            lastObservedIndex = nil
            return
        }
        let newIndex = player.currentIndex
        guard track.id != lastObservedTrackID else {
            lastObservedIndex = newIndex
            return
        }
        let now = Date()
        let pending = pendingCardDirection.flatMap {
            now.timeIntervalSince($0.issuedAt) <= PlayerGestureMetrics.pendingDirectionLifetime
                ? $0.direction
                : nil
        }

        let resolved: PlayerCardDirection
        if let pending {
            resolved = pending
        } else if let oldIndex = lastObservedIndex,
                  let newIndex,
                  oldIndex != newIndex {
            if newIndex > oldIndex {
                resolved = .next
            } else if oldIndex == player.queue.count - 1,
                      newIndex == 0,
                      player.repeatMode == .all {
                // Automatic wrap-around at the end of the queue.
                resolved = .next
            } else {
                resolved = .previous
            }
        } else {
            // Automatic advance, crossfade, or an in-place source change.
            resolved = .next
        }

        lastObservedTrackID = track.id
        lastObservedIndex = newIndex
        pendingCardDirection = nil
        cardTransitionDirection = resolved
    }

    // MARK: - Top bar

    private func topBar(_ track: Track) -> some View {
        HStack(spacing: 12) {
            Button {
                Haptic.light()
                dismiss()
            } label: {
                topBarIcon("chevron.down")
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel("收起播放器")
            .accessibilityHint("轻点收起，或在顶部向下轻扫关闭，或从左向右轻扫返回")

            Spacer(minLength: 4)

            VStack(spacing: 3) {
                Text(showLyrics ? track.title : String(localized: "正在播放"))
                    .font(LXFont.caption(12, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.9))
                    .lineLimit(1)

                HStack(spacing: 4) {
                    if registry.autoRoute, player.activeSourceName != nil {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 8, weight: .bold))
                    }
                    Text(sourceLine)
                        .font(.system(size: 10, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .foregroundStyle(Color.white.opacity(0.5))
            }
            .frame(maxWidth: 200)

            Spacer(minLength: 4)

            Menu {
                playerMenu(track)
            } label: {
                topBarIcon("ellipsis")
            }
            .accessibilityLabel("更多操作")
        }
        .frame(height: 40)
        .contentShape(Rectangle())
        .simultaneousGesture(swipeDownDismissGesture)
    }

    private func topBarIcon(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 40, height: 40)
            .background(Circle().fill(Color.white.opacity(0.10)))
            .overlay(Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8))
    }

    private var sourceLine: String {
        if let source = player.activeSourceName {
            if let quality = player.activeQuality {
                return "\(source) · \(quality.shortLabel)"
            }
            return source
        }
        if player.errorMessage != nil {
            return String(localized: "播放失败")
        }
        return player.isLoading ? String(localized: "正在解析线路…") : "—"
    }

    @ViewBuilder
    private func playerMenu(_ track: Track) -> some View {
        Button {
            library.toggleFavorite(track)
            Haptic.light()
        } label: {
            Label(
                library.isFavorite(track)
                    ? String(localized: "取消收藏")
                    : String(localized: "收藏"),
                systemImage: library.isFavorite(track) ? "heart.slash" : "heart"
            )
        }

        Button {
            showPlaylistPicker = true
        } label: {
            Label("添加到歌单", systemImage: "text.badge.plus")
        }

        if track.kind == .remote {
            Button {
                app.startDownload(track)
            } label: {
                Label(
                    downloads.isDownloaded(track)
                        ? String(localized: "已下载")
                        : (downloads.isDownloading(track)
                            ? String(localized: "正在下载…")
                            : String(localized: "下载")),
                    systemImage: downloads.isDownloaded(track) ? "checkmark.circle" : "arrow.down.circle"
                )
            }
            .disabled(downloads.isDownloaded(track) || downloads.isDownloading(track))
        } else {
            Label("已离线可用", systemImage: "checkmark.circle")
        }

        Divider()

        Button {
            showQueue = true
        } label: {
            Label("播放队列", systemImage: "list.bullet")
        }

        if player.errorMessage != nil {
            Button {
                player.retryCurrentTrack()
            } label: {
                Label("重试播放", systemImage: "arrow.clockwise")
            }
        }

        Divider()

        Menu {
            ForEach(AudioEffectPreset.allCases) { preset in
                Button {
                    settings.settings.audioEffect = preset
                    Haptic.selection()
                } label: {
                    if settings.settings.audioEffect == preset {
                        Label(preset.title, systemImage: "checkmark")
                    } else {
                        Text(preset.title)
                    }
                }
            }
        } label: {
            Label(
                "音效 · \(settings.settings.audioEffect.title)",
                systemImage: "waveform"
            )
        }

        Menu {
            ForEach([0.6, 1.0, 1.3, 1.5], id: \.self) { value in
                Button {
                    settings.settings.audioEffectIntensity = value
                    Haptic.selection()
                } label: {
                    if abs(settings.settings.audioEffectIntensity - value) < 0.01 {
                        Label(String(format: "%.1f×", value), systemImage: "checkmark")
                    } else {
                        Text(String(format: "%.1f×", value))
                    }
                }
            }
        } label: {
            Label(
                String(
                    format: String(localized: "音效强度 · %.1f×"),
                    settings.settings.audioEffectIntensity
                ),
                systemImage: "dial.medium"
            )
        }

        Button {
            settings.settings.audioWorkbenchBypassed.toggle()
            Haptic.selection()
        } label: {
            Label(
                settings.settings.audioWorkbenchBypassed
                    ? String(localized: "A/B 对比 · 当前原声")
                    : String(localized: "A/B 对比 · 当前处理"),
                systemImage: "arrow.left.arrow.right.circle"
            )
        }

        Menu {
            Button("15 分钟后停止") {
                player.setSleepTimer(minutes: 15)
            }
            Button("30 分钟后停止") {
                player.setSleepTimer(minutes: 30)
            }
            Button("60 分钟后停止") {
                player.setSleepTimer(minutes: 60)
            }
            Divider()
            Button("本曲结束后停止") {
                player.setSleepTimerForEndOfTrack()
            }
            if player.sleepTimerMode != nil {
                Divider()
                Button(role: .destructive) {
                    player.cancelSleepTimer()
                } label: {
                    Label("取消睡眠定时", systemImage: "xmark.circle")
                }
            }
        } label: {
            Label(
                player.sleepTimerMode == nil
                    ? String(localized: "睡眠定时")
                    : String(
                        localized: "睡眠定时 · \(player.sleepTimerDescription ?? String(localized: "已开启"))"
                    ),
                systemImage: "moon.zzz"
            )
        }
    }

    // MARK: - Artwork and title

    private func artwork(_ track: Track, size: CGFloat) -> some View {
        // The card's rounded clip below already cuts off anything the artwork
        // view's own drop shadow would paint, so render that shadow only when
        // the card is used unclipped (the drag peek card).
        ArtworkView(track: track, size: size, cornerRadius: 28, shadow: false)
            .overlay(alignment: .bottom) {
                if showsLyricsPreview {
                    LyricsPreview(lyrics: parsedLyrics)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .onTapGesture {
                toggleLyrics()
            }
            .accessibilityLabel("歌词")
            .accessibilityHint("轻点打开全屏歌词，向上轻扫下一首，向下轻扫上一首，向右轻扫返回")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                toggleLyrics()
            }
            .accessibilityAction(named: Text("下一首")) {
                goToNextTrack()
            }
            .accessibilityAction(named: Text("上一首")) {
                goToPreviousTrack()
            }
            .animation(
                reduceMotion ? nil : .easeInOut(duration: 0.2),
                value: showsLyricsPreview
            )
    }

    private func titleSection(_ track: Track) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(track.title)
                .font(LXFont.display(27))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.72)

            Text("\(track.artist) · \(track.displayAlbum)")
                .font(LXFont.body(15, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.65))
                .lineLimit(1)

            chipsRow(track)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func chipsRow(_ track: Track) -> some View {
        HStack(spacing: 6) {
            if let errorMessage = player.errorMessage {
                failureChips(track: track, errorMessage: errorMessage)
            } else if let source = player.activeSourceName {
                let sourceOptions = player.sourceOptions(for: track)
                let savedPreference = player.savedPreference(for: track)
                let hasSavedSource = savedPreference?.sourceID != nil
                let sourceTag = CapsuleTag(
                    text: shortSourceName(source),
                    icon: registry.autoRoute ? "bolt.fill" : "dot.radiowaves.left.and.right",
                    tint: .white,
                    filled: true
                )
                if sourceOptions.count > 1 || hasSavedSource {
                    Menu {
                        if hasSavedSource {
                            Button {
                                player.reloadCurrentTrackUsingAutomaticSource()
                                Haptic.selection()
                            } label: {
                                Label("自动选择音源", systemImage: "arrow.triangle.2.circlepath")
                            }
                            Divider()
                        }
                        ForEach(sourceOptions) { option in
                            sourceOptionButton(option, hasSavedSource: hasSavedSource)
                        }
                    } label: {
                        sourceTag
                    }
                    .accessibilityLabel("音源 \(source)，点击切换")
                    .accessibilityHint("轻点选择其他音源")
                } else {
                    sourceTag
                }

                if let quality = player.activeQuality {
                    let qualities = availableQualities(for: track)
                    let savedQuality = player.savedQuality(for: track)
                    let hasSavedQuality = savedQuality != nil
                    let qualityTag = CapsuleTag(
                        text: quality.shortLabel,
                        icon: "waveform",
                        tint: .white,
                        filled: false
                    )
                    if qualities.count > 1 || hasSavedQuality {
                        Menu {
                            if hasSavedQuality {
                                Button {
                                    player.reloadCurrentTrackUsingAutomaticQuality()
                                    Haptic.selection()
                                } label: {
                                    Label("自动选择音质", systemImage: "arrow.triangle.2.circlepath")
                                }
                                Divider()
                            }
                            ForEach(qualities, id: \.self) { option in
                                Button {
                                    player.switchCurrentQuality(to: option)
                                    Haptic.selection()
                                } label: {
                                    if savedQuality == option
                                        || (!hasSavedQuality && player.activeQuality == option) {
                                        Label(
                                            "\(option.title) · \(option.shortLabel)",
                                            systemImage: "checkmark"
                                        )
                                    } else {
                                        Text("\(option.title) · \(option.shortLabel)")
                                    }
                                }
                            }
                        } label: {
                            qualityTag
                        }
                        .accessibilityLabel("音质 \(quality.shortLabel)，点击切换")
                    } else {
                        qualityTag
                    }
                }

                let effectTitle = settings.settings.audioEffect == .off
                    ? String(localized: "原声")
                    : settings.settings.audioEffect.title
                Menu {
                    ForEach(AudioEffectPreset.allCases) { preset in
                        Button {
                            settings.settings.audioEffect = preset
                            Haptic.selection()
                        } label: {
                            if settings.settings.audioEffect == preset {
                                Label(preset.title, systemImage: "checkmark")
                            } else {
                                Text(preset.title)
                            }
                        }
                    }
                } label: {
                    CapsuleTag(
                        text: effectTitle,
                        icon: "waveform",
                        tint: .white,
                        filled: false
                    )
                }
                .accessibilityLabel("音效 \(effectTitle)，点击切换")
            } else {
                HStack(spacing: 6) {
                    if suppressIndeterminateProgress {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.7))
                    } else {
                        ProgressView()
                            .tint(Color.white.opacity(0.7))
                            .scaleEffect(0.7)
                    }
                    Text("正在解析播放地址…")
                        .font(LXFont.caption(12))
                        .foregroundStyle(Color.white.opacity(0.5))
                }
            }
        }
        .frame(height: 24)
        .lineLimit(1)
    }

    /// Failure state: keep the error visible and turn the tag into a menu that
    /// can retry, switch back to automatic routing, or pick any candidate
    /// source. Works even when resolution failed and `activeSourceName` is nil.
    @ViewBuilder
    private func failureChips(track: Track, errorMessage: String) -> some View {
        let sourceOptions = player.sourceOptions(for: track)
        let hasSavedSource = player.savedPreference(for: track)?.sourceID != nil
        let primaryID = track.primaryCandidate?.id
        if track.kind == .remote {
            Menu {
                Text(errorMessage)
                    .font(.footnote)
                    .lineLimit(3)
                Divider()
                Button {
                    player.retryCurrentTrack()
                    Haptic.selection()
                } label: {
                    Label("重试", systemImage: "arrow.clockwise")
                }
                Button {
                    player.reloadCurrentTrackUsingAutomaticSource()
                    Haptic.selection()
                } label: {
                    Label("自动选择音源", systemImage: "arrow.triangle.2.circlepath")
                }
                if !sourceOptions.isEmpty {
                    Divider()
                    ForEach(sourceOptions) { option in
                        sourceOptionButton(
                            option,
                            hasSavedSource: hasSavedSource,
                            isPrimary: option.id == primaryID,
                            marksCurrent: true
                        )
                    }
                }
                Divider()
                Button {
                    app.selectedTab = .sources
                    dismiss()
                } label: {
                    Label("管理音源", systemImage: "slider.horizontal.3")
                }
            } label: {
                HStack(spacing: 4) {
                    CapsuleTag(
                        text: sourceOptions.isEmpty
                            ? "播放失败 · 重试"
                            : "播放失败 · 切换音源",
                        icon: "exclamationmark.triangle.fill",
                        tint: Color(hex: "#FF6B7A"),
                        filled: true
                    )
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.55))
                }
            }
            .accessibilityLabel(
                sourceOptions.isEmpty
                    ? String(localized: "播放失败，重试")
                    : String(localized: "播放失败，切换音源")
            )
            .accessibilityHint(String(localized: "轻点重试或选择其他音源"))
        } else {
            Button {
                player.retryCurrentTrack()
                Haptic.selection()
            } label: {
                CapsuleTag(
                    text: "播放失败 · 重试",
                    icon: "exclamationmark.triangle.fill",
                    tint: Color(hex: "#FF6B7A"),
                    filled: true
                )
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel(String(localized: "播放失败，重试"))
        }
    }

    /// One candidate row for the source menus. Unavailable candidates are
    /// disabled and marked so the user can tell why they cannot be chosen.
    @ViewBuilder
    private func sourceOptionButton(
        _ option: PlaybackSourceOption,
        hasSavedSource: Bool,
        isPrimary: Bool = false,
        marksCurrent: Bool = false
    ) -> some View {
        let isUnavailable = !player.isSourceAvailable(option.candidate)
        Button {
            if isPrimary {
                player.retryCurrentTrack()
            } else {
                player.switchCurrentSource(to: option.candidate)
            }
            Haptic.selection()
        } label: {
            let label = isUnavailable
                ? "\(sourceOptionLabel(option)) · \(String(localized: "不可用"))"
                : sourceOptionLabel(option)
            if option.isSaved || option.isCurrent && (!hasSavedSource || marksCurrent) {
                Label(label, systemImage: "checkmark")
            } else {
                Text(label)
            }
        }
        .disabled(isUnavailable)
    }

    private func availableQualities(for track: Track) -> [AudioQuality] {
        var qualities = Set(track.qualities)
        for candidate in track.allCandidates {
            qualities.formUnion(candidate.qualities)
        }
        if qualities.isEmpty, let active = player.activeQuality {
            qualities.insert(active)
        }
        return qualities.sorted(by: >)
    }

    private func shortSourceName(_ value: String) -> String {
        value.count > 16 ? String(value.prefix(15)) + "…" : value
    }

    private func sourceOptionLabel(_ option: PlaybackSourceOption) -> String {
        var parts = [option.sourceName]
        if let high = option.qualities.first, let low = option.qualities.last {
            parts.append(
                high == low
                    ? high.shortLabel
                    : "\(low.shortLabel)–\(high.shortLabel)"
            )
        }
        if let latency = option.recentLatencyMs {
            parts.append("\(latency)ms")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Bottom controls

    private func bottomControls(_ track: Track) -> some View {
        VStack(spacing: 10) {
            if freezePlaybackClockUI {
                StaticPlayerProgressSection()
            } else {
                PlayerProgressSection()
            }
            transportRow
            utilityRow(track)
        }
    }

    private var transportRow: some View {
        HStack(spacing: 0) {
            smallControl(
                systemName: "shuffle",
                isActive: player.isShuffled,
                accessibilityLabel: "随机播放"
            ) {
                player.toggleShuffle()
            }
            .frame(maxWidth: .infinity)

            smallControl(
                systemName: "backward.end.fill",
                isActive: false,
                accessibilityLabel: "上一首"
            ) {
                goToPreviousTrack()
            }
            .frame(maxWidth: .infinity)

            playButton
                .frame(width: 86)

            smallControl(
                systemName: "forward.end.fill",
                isActive: false,
                accessibilityLabel: "下一首"
            ) {
                goToNextTrack()
            }
            .frame(maxWidth: .infinity)

            smallControl(
                systemName: player.repeatMode.iconName,
                isActive: player.repeatMode != .off,
                accessibilityLabel: "循环模式"
            ) {
                player.cycleRepeatMode()
            }
            .frame(maxWidth: .infinity)
        }
        .frame(height: 76)
    }

    private var playButton: some View {
        Button {
            Haptic.medium()
            player.togglePlayPause()
        } label: {
            ZStack {
                Circle()
                    .fill(settings.settings.accent.gradient)
                    .frame(width: 72, height: 72)
                    .shadow(color: settings.settings.accent.primary.opacity(0.36), radius: 12, x: 0, y: 6)

                if player.isLoading {
                    if suppressIndeterminateProgress {
                        Image(systemName: "hourglass")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(.white)
                    } else {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(0.95)
                    }
                } else {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(.white)
                        .offset(x: player.isPlaying ? 0 : 2)
                }
            }
            .frame(width: 76, height: 76)
        }
        .buttonStyle(PressableButtonStyle(scale: 0.94))
        .disabled(player.isLoading)
        .accessibilityLabel(
            player.isPlaying ? String(localized: "暂停") : String(localized: "播放")
        )
    }

    private func smallControl(
        systemName: String,
        isActive: Bool,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            Haptic.light()
            action()
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(isActive ? settings.settings.accent.primary : Color.white.opacity(0.68))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle(scale: 0.90))
        .accessibilityLabel(Text(AppLocalization.string(accessibilityLabel)))
    }

    private func utilityRow(_ track: Track) -> some View {
        let favorite = library.isFavorite(track)
        let isDownloaded = downloads.isDownloaded(track)
        let isDownloading = downloads.isDownloading(track)
        let isOffline = track.kind != .remote

        return HStack(spacing: 0) {
            utilityButton(
                systemName: favorite ? "heart.fill" : "heart",
                title: "收藏",
                isActive: favorite
            ) {
                library.toggleFavorite(track)
            }

            utilityButton(
                systemName: showLyrics ? "photo" : "quote.bubble",
                title: showLyrics ? "封面" : "歌词",
                isActive: showLyrics
            ) {
                toggleLyrics()
            }

            utilityButton(
                systemName: "text.badge.plus",
                title: "歌单",
                isActive: false
            ) {
                showPlaylistPicker = true
            }

            Button {
                app.startDownload(track)
            } label: {
                VStack(spacing: 5) {
                    Group {
                        if isDownloading {
                            if suppressIndeterminateProgress {
                                Image(systemName: "arrow.down.circle")
                                    .font(.system(size: 18, weight: .semibold))
                            } else {
                                ProgressView()
                                    .tint(Color.white.opacity(0.75))
                                    .scaleEffect(0.68)
                            }
                        } else {
                            Image(systemName: (isDownloaded || isOffline) ? "checkmark.circle.fill" : "arrow.down.circle")
                                .font(.system(size: 18, weight: .semibold))
                        }
                    }
                    .frame(height: 20)

                    Text(
                        isDownloading
                            ? String(localized: "下载中")
                            : (isDownloaded
                                ? String(localized: "已下载")
                                : (isOffline
                                    ? String(localized: "离线")
                                    : String(localized: "下载")))
                    )
                        .font(.system(size: 10, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
                .foregroundStyle(
                    (isDownloaded || isOffline)
                        ? settings.settings.accent.primary
                        : Color.white.opacity(0.62)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle(scale: 0.92))
            .disabled(isDownloaded || isDownloading || isOffline)
            .accessibilityLabel(
                isDownloaded
                    ? String(localized: "已下载")
                    : (isOffline
                        ? String(localized: "已离线可用")
                        : String(localized: "下载"))
            )

            utilityButton(
                systemName: "list.bullet",
                title: "队列",
                isActive: showQueue
            ) {
                showQueue = true
            }
        }
        .frame(height: 38)
    }

    private func utilityButton(
        systemName: String,
        title: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            Haptic.light()
            action()
        } label: {
            VStack(spacing: 5) {
                Image(systemName: systemName)
                    .font(.system(size: 18, weight: .semibold))
                    .frame(height: 20)
                Text(AppLocalization.string(title))
                    .font(.system(size: 10, weight: .semibold))
            }
            .frame(maxWidth: .infinity)
            .foregroundStyle(isActive ? settings.settings.accent.primary : Color.white.opacity(0.62))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle(scale: 0.92))
    }

    private func toggleLyrics() {
        Haptic.light()
        if reduceMotion {
            showLyrics.toggle()
        } else {
            withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) {
                showLyrics.toggle()
            }
        }
    }

    private func dismissLyrics() {
        guard showLyrics else { return }
        Haptic.light()
        if reduceMotion {
            showLyrics = false
        } else {
            withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) {
                showLyrics = false
            }
        }
    }

    // MARK: - Lyrics

    /// Lyrics load for the cover view too, so the two-line preview can render.
    private var showsLyricsPreview: Bool {
        !freezePlaybackClockUI && !showLyrics && !isLoadingLyrics
            && (parsedLyrics?.isEmpty == false)
    }

    private var lyricsTaskKey: String {
        "\(player.currentTrack?.id ?? "none")|\(settings.settings.useOnlineLyrics)"
    }

    private func loadLyricsIfNeeded() async {
        guard let track = player.currentTrack else {
            parsedLyrics = nil
            isLoadingLyrics = false
            return
        }
        let expectedID = track.id
        isLoadingLyrics = true
        parsedLyrics = nil
        let result = await lyricsService.lyrics(for: track)
        guard !Task.isCancelled, player.currentTrack?.id == expectedID else { return }
        parsedLyrics = result
        isLoadingLyrics = false
    }
}

// MARK: - Card transition helpers

/// Direction of the next track change. `.next` is also the default for
/// automatic advances (track end, crossfade, remote next).
private enum PlayerCardDirection: Equatable {
    case next
    case previous
}

private struct PendingCardDirection {
    let direction: PlayerCardDirection
    let issuedAt: Date
}

/// The center card only follows one axis per gesture so a diagonal swipe
/// cannot simultaneously move and dismiss the card.
private enum CenterDragAxis: Equatable {
    case vertical
    case horizontal
}

private struct PlayerProgressSection: View {
    @EnvironmentObject private var player: PlaybackController
    @EnvironmentObject private var clock: PlaybackClock
    @State private var scrubValue: Double?

    var body: some View {
        VStack(spacing: 5) {
            SeekBar(
                value: Binding(
                    get: { scrubValue ?? clock.currentTime },
                    set: { scrubValue = $0 }
                ),
                range: 0...max(clock.duration, 0.1),
                onEditingChanged: { editing in
                    if !editing {
                        if let value = scrubValue {
                            player.seek(to: value)
                        }
                        scrubValue = nil
                    }
                }
            )
            .disabled(clock.duration <= 0)

            HStack {
                Text(displayedTime.lxClock)
                Spacer()
                Text("-" + remainingTime.lxClock)
            }
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(Color.white.opacity(0.48))
        }
        .onChange(of: player.currentTrack?.id) { _, _ in
            scrubValue = nil
        }
    }

    private var displayedTime: TimeInterval {
        let raw = scrubValue ?? clock.currentTime
        return min(max(raw, 0), max(clock.duration, 0))
    }

    private var remainingTime: TimeInterval {
        max(0, clock.duration - displayedTime)
    }
}

/// UI-test-only stand-in for `PlayerProgressSection`. The real section observes
/// `PlaybackClock`, which publishes several times per second while a track is
/// playing. This static version keeps the player layout without subscribing to
/// that clock, so XCUITest can see the app become idle.
private struct StaticPlayerProgressSection: View {
    var body: some View {
        VStack(spacing: 5) {
            SeekBar(
                value: .constant(0),
                range: 0...1,
                onEditingChanged: { _ in }
            )
            .disabled(true)

            HStack {
                Text("0:00")
                Spacer()
                Text("-0:00")
            }
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(Color.white.opacity(0.48))
        }
    }
}

private struct PlayerBackdrop: View, Equatable {
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool {
        systemReduceMotion || ProcessInfo.processInfo.arguments.contains("-uiTestsDisableAnimations")
    }
    let track: Track
    let accent: AccentTheme

    static func == (lhs: PlayerBackdrop, rhs: PlayerBackdrop) -> Bool {
        lhs.track.identityKey == rhs.track.identityKey
            && lhs.accent == rhs.accent
    }

    var body: some View {
        // A full-screen blurred, scaled cover used to be re-blurred for every
        // player transition and while the app was under memory pressure. The
        // artwork-derived color wash keeps the mood of the cover at a fraction
        // of the GPU cost, without any live blur or material.
        let palette = ArtworkPalette.colors(for: track.identityKey)
        ZStack {
            Color.black

            LinearGradient(
                colors: [
                    palette[0].opacity(0.46),
                    palette[1].opacity(0.26),
                    Color.black
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            RadialGradient(
                colors: [accent.primary.opacity(0.18), .clear],
                center: .topTrailing,
                startRadius: 20,
                endRadius: 380
            )

            LinearGradient(
                stops: [
                    .init(color: Color.black.opacity(0.18), location: 0),
                    .init(color: Color.black.opacity(0.54), location: 0.5),
                    .init(color: Color.black.opacity(0.92), location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
        .animation(
            reduceMotion ? nil : .easeInOut(duration: 0.4),
            value: track.identityKey
        )
    }
}
