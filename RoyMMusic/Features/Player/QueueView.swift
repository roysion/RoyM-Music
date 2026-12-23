import SwiftUI

struct QueueView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: PlaybackController
    @EnvironmentObject private var settings: SettingsStore
    @State private var isEditing = false

    private var hasUpcoming: Bool {
        guard let index = player.currentIndex else { return false }
        return index < player.queue.count - 1
    }

    var body: some View {
        ZStack {
            // Static backdrop instead of the animated aurora: the queue sheet is
            // often open while playback advances, and a live material over
            // moving blobs is one of the most expensive combinations.
            LXPalette.background
                .ignoresSafeArea()

            RadialGradient(
                colors: [settings.settings.accent.primary.opacity(0.20), .clear],
                center: .topTrailing,
                startRadius: 10,
                endRadius: 360
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                header
                    .padding(.horizontal, 20)
                    .padding(.top, 18)
                    .padding(.bottom, 12)

                if player.queue.isEmpty {
                    EmptyStateView(
                        icon: "list.bullet",
                        title: "队列是空的",
                        message: "播放歌曲后，播放队列会显示在这里。"
                    )
                    Spacer()
                } else if isEditing {
                    List {
                        ForEach(Array(player.queue.enumerated()), id: \.element.id) { index, track in
                            queueRow(track: track, index: index, editing: true)
                                .listRowInsets(
                                    EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10)
                                )
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                        }
                        .onMove { source, destination in
                            player.moveQueue(fromOffsets: source, toOffset: destination)
                            Haptic.selection()
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .environment(\.editMode, .constant(.active))
                    .padding(.horizontal, 16)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(player.queue.enumerated()), id: \.element.id) { index, track in
                                queueRow(track: track, index: index)
                                if index < player.queue.count - 1 {
                                    Divider()
                                        .overlay(LXPalette.divider)
                                        .padding(.leading, 70)
                                }
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background {
                            RoundedRectangle(cornerRadius: 26, style: .continuous)
                                .fill(LXPalette.card.opacity(0.92))
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: 26, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
                        }
                        .shadow(color: Color.black.opacity(0.12), radius: 12, x: 0, y: 6)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 24)
                    }
                    .scrollIndicators(.hidden)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(32)
        .onChange(of: player.isShuffled) { _, shuffled in
            if shuffled { isEditing = false }
        }
        .onChange(of: player.queue.count) { _, count in
            if count <= 1 { isEditing = false }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("播放队列")
                    .font(LXFont.title(22))
                    .foregroundStyle(LXPalette.textPrimary)
                Text(headerSubtitle)
                    .font(LXFont.caption(12))
                    .foregroundStyle(LXPalette.textSecondary)
            }

            Spacer()

            Button {
                Haptic.light()
                isEditing.toggle()
            } label: {
                Text(
                    isEditing
                        ? String(localized: "完成")
                        : String(localized: "排序")
                )
                    .font(LXFont.caption(12, weight: .semibold))
                    .foregroundStyle(
                        player.queue.count > 1 && !player.isShuffled
                            ? LXPalette.textSecondary
                            : LXPalette.textTertiary
                    )
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(LXPalette.card.opacity(0.75)))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 0.8))
            }
            .buttonStyle(.plain)
            .disabled(player.queue.count <= 1 || player.isShuffled)
            .opacity(player.queue.count > 1 && !player.isShuffled ? 1 : 0.45)

            Button {
                Haptic.light()
                player.clearUpcoming()
            } label: {
                Text("清空待播")
                    .font(LXFont.caption(12, weight: .semibold))
                    .foregroundStyle(hasUpcoming ? LXPalette.textSecondary : LXPalette.textTertiary)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(LXPalette.card.opacity(0.75)))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 0.8))
            }
            .buttonStyle(.plain)
            .disabled(!hasUpcoming)
            .opacity(hasUpcoming ? 1 : 0.45)

            LXIconButton(systemName: "xmark", size: 38) {
                dismiss()
            }
        }
    }

    private var headerSubtitle: String {
        guard let index = player.currentIndex, !player.queue.isEmpty else {
            return String(localized: "\(player.queue.count) 首歌曲")
        }
        return String(
            localized: "\(player.queue.count) 首歌曲 · 正在播放第 \(index + 1) 首"
        )
    }

    private func queueRow(track: Track, index: Int, editing: Bool = false) -> some View {
        let isCurrent = player.currentIndex == index
        return HStack(spacing: 10) {
            Button {
                Haptic.light()
                player.jump(toQueueIndex: index)
            } label: {
                HStack(spacing: 12) {
                    ArtworkView(track: track, size: 48, cornerRadius: 14, shadow: false)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(track.title)
                            .font(LXFont.body(14, weight: .semibold))
                            .foregroundStyle(isCurrent ? settings.settings.accent.primary : LXPalette.textPrimary)
                            .lineLimit(1)
                        Text(track.artist)
                            .font(LXFont.caption(12))
                            .foregroundStyle(LXPalette.textSecondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .buttonStyle(.plain)

            if isCurrent {
                HStack(spacing: 6) {
                    PlayingIndicator(isPlaying: player.isPlaying)
                    Text("正在播放")
                        .font(LXFont.caption(10, weight: .semibold))
                        .foregroundStyle(settings.settings.accent.primary)
                }
                .padding(.leading, 4)
            } else if !editing {
                if let badge = cacheBadge(for: track, index: index) {
                    badge
                }
                Menu {
                    Button {
                        player.jump(toQueueIndex: index)
                    } label: {
                        Label("立即播放", systemImage: "play.fill")
                    }
                    Button(role: .destructive) {
                        player.removeFromQueue(at: index)
                    } label: {
                        Label("从队列移除", systemImage: "minus.circle")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(LXPalette.textTertiary)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("更多操作")
            }
        }
        .padding(.vertical, 8)
        .contextMenu {
            if !isCurrent {
                Button {
                    player.jump(toQueueIndex: index)
                } label: {
                    Label("立即播放", systemImage: "play.fill")
                }
                Button(role: .destructive) {
                    player.removeFromQueue(at: index)
                } label: {
                    Label("从队列移除", systemImage: "minus.circle")
                }
            }
        }
    }

    /// Prepared/解析中/failed lookahead indicator for the next three tracks and
    /// the immediate previous track. Rows outside the lookahead window stay
    /// visually unchanged.
    private func cacheBadge(for track: Track, index: Int) -> QueueCacheBadge? {
        guard let current = player.currentIndex else { return nil }
        if index > current, let state = player.prefetchStates[track.id] {
            return QueueCacheBadge(state: state, isPrevious: false)
        }
        if player.previousPrefetchTrackID == track.id,
           let state = player.previousPrefetchState {
            return QueueCacheBadge(state: state, isPrevious: true)
        }
        return nil
    }
}

private struct QueueCacheBadge: View {
    let state: PlaybackCacheState
    let isPrevious: Bool

    private var title: String {
        switch state {
        case .preparing: return String(localized: "解析中")
        case .ready:
            return isPrevious
                ? String(localized: "上一首已预载")
                : String(localized: "已预载")
        case .failed: return String(localized: "预载失败")
        }
    }

    private var tint: Color {
        switch state {
        case .ready: return LXPalette.textSecondary
        case .preparing: return LXPalette.textTertiary
        case .failed: return LXPalette.danger
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            if state == .preparing {
                ProgressView()
                    .controlSize(.mini)
                    .tint(tint)
            } else {
                Image(systemName: state == .failed
                      ? "exclamationmark.triangle.fill"
                      : (isPrevious ? "arrow.uturn.backward.circle.fill" : "checkmark.circle.fill"))
                    .font(.system(size: 9, weight: .bold))
            }
            Text(title)
                .font(LXFont.caption(9, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(Capsule().fill(tint.opacity(0.10)))
        .overlay(Capsule().strokeBorder(tint.opacity(0.18), lineWidth: 0.6))
        .accessibilityLabel(title)
    }
}
