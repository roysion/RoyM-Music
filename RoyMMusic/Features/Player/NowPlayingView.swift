import SwiftUI
import Foundation

struct NowPlayingView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
    @State private var verticalSwipeOffset: CGFloat = 0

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
        .preferredColorScheme(.dark)
        .background(
            EdgeSwipeBack {
                Haptic.light()
                dismiss()
            }
        )
        .task(id: lyricsTaskKey) {
            await loadLyricsIfNeeded()
        }
        .onChange(of: player.currentTrack?.id) { _, _ in
            verticalSwipeOffset = 0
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

            if showLyrics {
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
            } else {
                VStack(spacing: 0) {
                    Spacer(minLength: 4)

                    artwork(track, size: artSize)

                    Spacer(minLength: 12)

                    titleSection(track)

                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
                .simultaneousGesture(verticalSwipeGesture)
                .offset(y: verticalSwipeOffset)
            }

            bottomControls(track)
        }
        .padding(.horizontal, 24)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .frame(width: size.width, height: size.height, alignment: .top)
    }

    private var verticalSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 28)
            .onChanged { value in
                let vertical = value.translation.height
                let horizontal = value.translation.width
                guard abs(vertical) > abs(horizontal) * 1.2 else { return }
                verticalSwipeOffset = max(-28, min(28, vertical * 0.16))
            }
            .onEnded { value in
                let vertical = value.translation.height
                let horizontal = value.translation.width
                if reduceMotion {
                    verticalSwipeOffset = 0
                } else {
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                        verticalSwipeOffset = 0
                    }
                }
                if horizontal > 84,
                   horizontal > abs(vertical) * 1.2,
                   value.startLocation.x < 200 {
                    Haptic.light()
                    dismiss()
                    return
                }
                guard abs(vertical) > 64, abs(vertical) > abs(horizontal) * 1.35 else {
                    return
                }
                Haptic.light()
                if vertical < 0 {
                    player.next()
                } else {
                    player.previous()
                }
            }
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
            .accessibilityHint("轻点收起，或从左向右滑动返回")

            Spacer(minLength: 4)

            VStack(spacing: 3) {
                Text(showLyrics ? track.title : "正在播放")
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
        return player.isLoading ? "正在解析线路…" : "—"
    }

    @ViewBuilder
    private func playerMenu(_ track: Track) -> some View {
        Button {
            library.toggleFavorite(track)
            Haptic.light()
        } label: {
            Label(
                library.isFavorite(track) ? "取消收藏" : "收藏",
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
                    downloads.isDownloaded(track) ? "已下载" : (downloads.isDownloading(track) ? "正在下载…" : "下载"),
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
                player.togglePlayPause()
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
                    format: "音效强度 · %.1f×",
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
                    ? "A/B 对比 · 当前原声"
                    : "A/B 对比 · 当前处理",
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
                    ? "睡眠定时"
                    : "睡眠定时 · \(player.sleepTimerDescription ?? "已开启")",
                systemImage: "moon.zzz"
            )
        }
    }

    // MARK: - Artwork and title

    private func artwork(_ track: Track, size: CGFloat) -> some View {
        ArtworkView(track: track, size: size, cornerRadius: 28)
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
            .accessibilityHint("轻点打开全屏歌词")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                toggleLyrics()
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
            if player.errorMessage != nil {
                CapsuleTag(
                    text: "播放失败 · 点击播放键重试",
                    icon: "exclamationmark.triangle.fill",
                    tint: Color(hex: "#FF6B7A"),
                    filled: true
                )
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
                            Button {
                                player.switchCurrentSource(to: option.candidate)
                                Haptic.selection()
                            } label: {
                                let label = sourceOptionLabel(option)
                                if option.isSaved || (!hasSavedSource && option.isCurrent) {
                                    Label(
                                        label,
                                        systemImage: "checkmark"
                                    )
                                } else {
                                    Text(label)
                                }
                            }
                        }
                    } label: {
                        sourceTag
                    }
                    .accessibilityLabel("音源 \(source)，点击切换")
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
                    ? "原声"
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
                    ProgressView()
                        .tint(Color.white.opacity(0.7))
                        .scaleEffect(0.7)
                    Text("正在解析播放地址…")
                        .font(LXFont.caption(12))
                        .foregroundStyle(Color.white.opacity(0.5))
                }
            }
        }
        .frame(height: 24)
        .lineLimit(1)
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
            PlayerProgressSection()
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
                player.previous()
            }
            .frame(maxWidth: .infinity)

            playButton
                .frame(width: 86)

            smallControl(
                systemName: "forward.end.fill",
                isActive: false,
                accessibilityLabel: "下一首"
            ) {
                player.next()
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
                    .shadow(color: settings.settings.accent.primary.opacity(0.45), radius: 20, x: 0, y: 10)

                if player.isLoading {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(0.95)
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
        .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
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
        .accessibilityLabel(accessibilityLabel)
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
                            ProgressView()
                                .tint(Color.white.opacity(0.75))
                                .scaleEffect(0.68)
                        } else {
                            Image(systemName: (isDownloaded || isOffline) ? "checkmark.circle.fill" : "arrow.down.circle")
                                .font(.system(size: 18, weight: .semibold))
                        }
                    }
                    .frame(height: 20)

                    Text(isDownloading ? "下载中" : (isDownloaded ? "已下载" : (isOffline ? "离线" : "下载")))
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
            .accessibilityLabel(isDownloaded ? "已下载" : (isOffline ? "已离线可用" : "下载"))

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
                Text(title)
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
        !showLyrics && !isLoadingLyrics && (parsedLyrics?.isEmpty == false)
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

private struct PlayerBackdrop: View, Equatable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let track: Track
    let accent: AccentTheme

    static func == (lhs: PlayerBackdrop, rhs: PlayerBackdrop) -> Bool {
        lhs.track.id == rhs.track.id
            && lhs.track.coverURL == rhs.track.coverURL
            && lhs.track.coverAssetName == rhs.track.coverAssetName
            && lhs.track.localCoverFile == rhs.track.localCoverFile
            && lhs.accent == rhs.accent
    }

    var body: some View {
        ZStack {
            Color.black

            GeometryReader { proxy in
                ArtworkImage(track: track)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
                    .scaleEffect(1.38)
                    .blur(radius: 48)
                    .opacity(0.82)
            }
            .ignoresSafeArea()

            LinearGradient(
                stops: [
                    .init(color: Color.black.opacity(0.18), location: 0),
                    .init(color: Color.black.opacity(0.54), location: 0.5),
                    .init(color: Color.black.opacity(0.92), location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            RadialGradient(
                colors: [accent.primary.opacity(0.24), .clear],
                center: .topTrailing,
                startRadius: 20,
                endRadius: 380
            )
            .blendMode(.plusLighter)
        }
        .ignoresSafeArea()
        .animation(
            reduceMotion ? nil : .easeInOut(duration: 0.5),
            value: track.id
        )
    }
}
