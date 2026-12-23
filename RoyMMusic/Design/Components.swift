import SwiftUI
import Foundation
import UIKit

struct SectionHeader: View {
    let title: String
    var subtitle: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(AppLocalization.string(title))
                    .font(LXFont.title(21))
                    .foregroundStyle(LXPalette.textPrimary)
                if let subtitle {
                    Text(AppLocalization.string(subtitle))
                        .font(LXFont.caption(12))
                        .foregroundStyle(LXPalette.textTertiary)
                }
            }
            Spacer(minLength: 12)
            if let actionTitle, let action {
                Button(action: action) {
                    HStack(spacing: 3) {
                        Text(AppLocalization.string(actionTitle))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .font(LXFont.caption(12, weight: .semibold))
                    .foregroundStyle(LXPalette.textSecondary)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct LXIconButton: View {
    let systemName: String
    var size: CGFloat = 40
    var tint: Color = LXPalette.textPrimary
    var action: () -> Void

    var body: some View {
        Button {
            Haptic.light()
            action()
        } label: {
            Image(systemName: systemName)
                .font(.system(size: size * 0.4, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: size, height: size)
                .background(Circle().fill(LXPalette.card.opacity(0.78)))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8))
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityLabel(Text(systemName))
    }
}

struct CapsuleTag: View {
    let text: String
    var icon: String? = nil
    var tint: Color = LXPalette.textSecondary
    var filled: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 9, weight: .bold))
            }
            Text(AppLocalization.string(text))
                .font(LXFont.caption(10, weight: .bold))
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background {
            Capsule()
                .fill(tint.opacity(filled ? 0.22 : 0.12))
        }
        .overlay {
            Capsule()
                .strokeBorder(tint.opacity(filled ? 0.35 : 0.18), lineWidth: 0.7)
        }
    }
}

struct PrimaryButton: View {
    let title: String
    var icon: String? = "play.fill"
    var expand: Bool = false
    let action: () -> Void

    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        Button {
            Haptic.medium()
            action()
        } label: {
            HStack(spacing: 8) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 13, weight: .bold))
                }
                Text(AppLocalization.string(title))
                    .font(LXFont.body(15, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 22)
            .frame(height: 50)
            .frame(maxWidth: expand ? .infinity : nil)
            .background {
                Capsule().fill(settings.settings.accent.gradient)
            }
            .overlay {
                Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
            }
            .shadow(color: settings.settings.accent.primary.opacity(0.32), radius: 16, x: 0, y: 8)
        }
        .buttonStyle(PressableButtonStyle())
    }
}

struct SearchBar: View {
    @Binding var text: String
    var placeholder: String = "搜索歌曲、歌手、专辑"
    var autoFocus: Bool = false
    var dismissFocus: Int = 0
    var onSubmit: (() -> Void)? = nil

    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(LXPalette.textTertiary)

            TextField(AppLocalization.string(placeholder), text: $text)
                .font(LXFont.body(16))
                .foregroundStyle(LXPalette.textPrimary)
                .focused($isFocused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit { onSubmit?() }

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(LXPalette.textTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 50)
        .background {
            Capsule()
                .fill(
                    LinearGradient(
                        colors: [
                            LXPalette.cardElevated.opacity(0.86),
                            LXPalette.card.opacity(0.72)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        }
        .overlay {
            Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
        }
        .shadow(color: Color.black.opacity(0.07), radius: 14, x: 0, y: 8)
        .task(id: autoFocus) {
            guard autoFocus else {
                isFocused = false
                return
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            isFocused = true
        }
        .onChange(of: dismissFocus) { _, _ in
            isFocused = false
        }
    }
}

struct PillSegmentedControl<Option: Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String

    @Namespace private var namespace
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @ObservedObject private var lowPower = LowPowerModeMonitor.shared

    private var reduceMotion: Bool {
        MotionPolicy.reducesDecorativeMotion(
            systemReduceMotion: systemReduceMotion,
            lowPowerMode: lowPower.isEnabled
        )
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                Button {
                    Haptic.selection()
                    // Only the capsule should move; keep the content switch
                    // free of a full-tree animation transaction.
                    selection = option
                } label: {
                    Text(AppLocalization.string(title(option)))
                        .font(LXFont.caption(13, weight: .semibold))
                        .foregroundStyle(selection == option ? LXPalette.textPrimary : LXPalette.textSecondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background {
                            if selection == option {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(LXPalette.card)
                                    .shadow(color: Color.black.opacity(0.08), radius: 6, x: 0, y: 3)
                                    .matchedGeometryEffect(id: "segment-selection", in: namespace)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(LXPalette.secondaryBackground.opacity(0.86))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.8)
        }
        .animation(
            reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.82),
            value: selection
        )
    }
}

/// A wrapping layout for recent-search chips and tags.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: proposal.width ?? widest, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

struct EmptyStateView: View {
    let icon: String
    let title: String
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                settings.settings.accent.primary.opacity(0.32),
                                settings.settings.accent.secondary.opacity(0.10),
                                .clear
                            ],
                            center: .center,
                            startRadius: 0,
                            endRadius: 55
                        )
                    )
                    .frame(width: 110, height: 110)
                Circle()
                    .fill(LXPalette.card.opacity(0.70))
                    .frame(width: 84, height: 84)
                Circle()
                    .strokeBorder(settings.settings.accent.primary.opacity(0.28), lineWidth: 1)
                    .frame(width: 84, height: 84)
                Image(systemName: icon)
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(settings.settings.accent.primary)

                // Small RoyM brand tile at the icon disc's lower-right, so
                // every empty state carries the app identity without replacing
                // the contextual SF Symbol.
                Image("BrandMark")
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 32, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
                    }
                    .shadow(color: Color.black.opacity(0.28), radius: 6, x: 0, y: 3)
                    .offset(x: 31, y: 31)
            }
            .frame(width: 108, height: 108)
            .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text(AppLocalization.string(title))
                    .font(LXFont.title(20))
                    .foregroundStyle(LXPalette.textPrimary)
                    .multilineTextAlignment(.center)
                Text(AppLocalization.string(message))
                    .font(LXFont.body(14))
                    .foregroundStyle(LXPalette.textSecondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(4)
            }

            if let actionTitle, let action {
                PrimaryButton(title: actionTitle, icon: "arrow.right", action: action)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 26)
        .padding(.vertical, 34)
    }
}

struct ToastView: View {
    let toast: ToastMessage
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: toast.icon)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(settings.settings.accent.primary)
            Text(AppLocalization.string(toast.message))
                .font(LXFont.body(13, weight: .medium))
                .foregroundStyle(LXPalette.textPrimary)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background {
            Capsule().fill(
                LinearGradient(
                    colors: [
                        LXPalette.cardElevated.opacity(0.90),
                        LXPalette.card.opacity(0.78)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
        }
        .overlay {
            Capsule().strokeBorder(Color.white.opacity(0.2), lineWidth: 0.8)
        }
        .shadow(color: Color.black.opacity(0.18), radius: 20, x: 0, y: 10)
        .padding(.horizontal, 24)
    }
}

struct PlayingIndicator: View {
    let isPlaying: Bool
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.isTabActive) private var isTabActive
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @ObservedObject private var lowPower = LowPowerModeMonitor.shared

    private var shouldAnimate: Bool {
        isPlaying
            && isTabActive
            && !MotionPolicy.reducesDecorativeMotion(
                systemReduceMotion: systemReduceMotion,
                lowPowerMode: lowPower.isEnabled
            )
    }

    var body: some View {
        let gradient = Gradient(colors: settings.settings.accent.colors)
        TimelineView(.animation(minimumInterval: 0.16, paused: !shouldAnimate)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            Canvas { canvas, size in
                for index in 0..<3 {
                    let phase: Double
                    if shouldAnimate {
                        phase = (sin(time * 4.2 + Double(index) * 1.35) + 1) / 2
                    } else {
                        phase = 0.25
                    }
                    let barHeight = 4 + CGFloat(phase) * 10
                    let rect = CGRect(
                        x: 1 + CGFloat(index) * 5.5,
                        y: size.height - barHeight,
                        width: 3,
                        height: barHeight
                    )
                    let shading = GraphicsContext.Shading.linearGradient(
                        gradient,
                        startPoint: CGPoint(x: rect.minX, y: rect.minY),
                        endPoint: CGPoint(x: rect.maxX, y: rect.maxY)
                    )
                    canvas.fill(
                        Path(roundedRect: rect, cornerRadius: 1.5),
                        with: shading
                    )
                }
            }
            .frame(width: 16, height: 16)
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

struct SourceIcon: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 46

    private var resolvedSymbol: String {
        UIImage(systemName: symbol) == nil ? "waveform" : symbol
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [tint.opacity(0.98), tint.opacity(0.58)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Image(systemName: resolvedSymbol)
                .font(.system(size: size * 0.40, weight: .semibold))
                .foregroundStyle(.white)
                .shadow(color: Color.black.opacity(0.18), radius: 4, x: 0, y: 2)
        }
        .frame(width: size, height: size)
        .overlay {
            RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
                .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.8)
        }
        .shadow(color: tint.opacity(0.26), radius: size * 0.22, x: 0, y: size * 0.12)
    }
}
