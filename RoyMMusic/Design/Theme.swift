import SwiftUI
import UIKit

extension Color {
    init(hex: String, fallback: UInt32 = 0x8E8E93) {
        let cleaned = hex
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        var value: UInt64 = 0
        let valid = cleaned.count == 6 || cleaned.count == 8
        if valid {
            Scanner(string: cleaned).scanHexInt64(&value)
        } else {
            value = UInt64(fallback)
        }
        let hasAlpha = cleaned.count == 8
        let red = CGFloat((value >> (hasAlpha ? 24 : 16)) & 0xFF) / 255.0
        let green = CGFloat((value >> (hasAlpha ? 16 : 8)) & 0xFF) / 255.0
        let blue = CGFloat((value >> (hasAlpha ? 8 : 0)) & 0xFF) / 255.0
        let alpha = hasAlpha ? CGFloat(value & 0xFF) / 255.0 : 1.0
        self.init(.sRGB, red: Double(red), green: Double(green), blue: Double(blue), opacity: Double(alpha))
    }

    static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            UIColor(hex: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }
}

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1.0) {
        let red = CGFloat((hex >> 16) & 0xFF) / 255.0
        let green = CGFloat((hex >> 8) & 0xFF) / 255.0
        let blue = CGFloat(hex & 0xFF) / 255.0
        self.init(red: red, green: green, blue: blue, alpha: alpha)
    }
}

enum LXPalette {
    static let background = Color.adaptive(light: 0xF5F2ED, dark: 0x07070C)
    static let secondaryBackground = Color.adaptive(light: 0xEBE6DF, dark: 0x0E0E15)
    static let card = Color.adaptive(light: 0xFFFFFF, dark: 0x15151E)
    static let cardElevated = Color.adaptive(light: 0xFFFFFF, dark: 0x1C1C29)
    static let textPrimary = Color.adaptive(light: 0x14141B, dark: 0xF7F7FB)
    static let textSecondary = Color.adaptive(light: 0x6C6C78, dark: 0xA4A4B5)
    static let textTertiary = Color.adaptive(light: 0x9999A5, dark: 0x6F6F80)
    static let stroke = Color.adaptive(light: 0x111118, dark: 0xFFFFFF).opacity(0.08)
    static let strokeStrong = Color.adaptive(light: 0x111118, dark: 0xFFFFFF).opacity(0.14)
    static let success = Color(hex: "#34C759")
    static let warning = Color(hex: "#FFB020")
    static let danger = Color(hex: "#FF453A")
    static let divider = Color.adaptive(light: 0x111118, dark: 0xFFFFFF).opacity(0.07)
}

extension AccentTheme {
    var colors: [Color] {
        [Color(hex: startHex), Color(hex: endHex)]
    }

    var gradient: LinearGradient {
        LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    var primary: Color { Color(hex: startHex) }
    var secondary: Color { Color(hex: endHex) }
}

extension AppearanceMode {
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum LXFont {
    /// Scales the app's custom point sizes with the system Dynamic Type
    /// setting while keeping the existing rounded/monospaced designs. The
    /// upper bound protects the player's fixed-height layout at accessibility
    /// sizes.
    private static func scaled(_ size: CGFloat, style: UIFont.TextStyle) -> CGFloat {
        min(UIFontMetrics(forTextStyle: style).scaledValue(for: size), size * 1.5)
    }

    static func display(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        .system(size: scaled(size, style: .largeTitle), weight: weight, design: .rounded)
    }

    static func title(_ size: CGFloat = 22, weight: Font.Weight = .semibold) -> Font {
        .system(size: scaled(size, style: .title2), weight: weight, design: .rounded)
    }

    static func body(_ size: CGFloat = 15, weight: Font.Weight = .regular) -> Font {
        .system(size: scaled(size, style: .body), weight: weight)
    }

    static func caption(_ size: CGFloat = 12, weight: Font.Weight = .medium) -> Font {
        .system(size: scaled(size, style: .caption1), weight: weight)
    }

    static func mono(_ size: CGFloat = 12) -> Font {
        .system(
            size: scaled(size, style: .caption1),
            weight: .regular,
            design: .monospaced
        )
    }
}

struct AuroraBackground: View {
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool {
        systemReduceMotion || ProcessInfo.processInfo.arguments.contains("-uiTestsDisableAnimations")
    }
    @State private var drift = false

    var body: some View {
        GeometryReader { proxy in
            let accent = settings.settings.accent
            let width = proxy.size.width
            let height = proxy.size.height
            ZStack {
                LXPalette.background

                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                accent.primary.opacity(0.30),
                                accent.primary.opacity(0.12),
                                .clear
                            ],
                            center: .center,
                            startRadius: 0,
                            endRadius: width * 0.50
                        )
                    )
                    .frame(width: width * 1.12, height: width * 1.12)
                    .offset(
                        x: drift ? -width * 0.30 : -width * 0.12,
                        y: drift ? -height * 0.28 : -height * 0.20
                    )

                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                accent.secondary.opacity(0.26),
                                accent.secondary.opacity(0.10),
                                .clear
                            ],
                            center: .center,
                            startRadius: 0,
                            endRadius: width * 0.45
                        )
                    )
                    .frame(width: width * 1.02, height: width * 1.02)
                    .offset(
                        x: drift ? width * 0.30 : width * 0.18,
                        y: drift ? -height * 0.06 : -height * 0.16
                    )

                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                Color(hex: "#38BDF8").opacity(0.16),
                                Color(hex: "#38BDF8").opacity(0.06),
                                .clear
                            ],
                            center: .center,
                            startRadius: 0,
                            endRadius: width * 0.40
                        )
                    )
                    .frame(width: width * 0.96, height: width * 0.96)
                    .offset(
                        x: drift ? width * 0.20 : -width * 0.22,
                        y: drift ? height * 0.30 : height * 0.42
                    )
            }
            .ignoresSafeArea()
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 16).repeatForever(autoreverses: true)) {
                    drift = true
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

struct PressableButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.97

    private var reduceMotion: Bool {
        UIAccessibility.isReduceMotionEnabled
            || ProcessInfo.processInfo.arguments.contains("-uiTestsDisableAnimations")
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(
                reduceMotion ? nil : .easeOut(duration: 0.16),
                value: configuration.isPressed
            )
    }
}

enum Haptic {
    static func light() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    static func medium() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    static func selection() {
        UISelectionFeedbackGenerator().selectionChanged()
    }

    static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    static func warning() {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }
}

extension View {
    /// A translucent, hairline-bordered card used throughout the app.
    func lxGlass(radius: CGFloat = 26, shadow: Bool = true) -> some View {
        self
            .background {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(LXPalette.card.opacity(0.28))
                    }
            }
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
            }
            .shadow(
                color: Color.black.opacity(shadow ? 0.10 : 0),
                radius: shadow ? 22 : 0,
                x: 0,
                y: shadow ? 12 : 0
            )
    }

    func lxCard(radius: CGFloat = 24, color: Color = LXPalette.card, shadow: Bool = true) -> some View {
        self
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(color)
            )
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(LXPalette.stroke, lineWidth: 0.8)
            }
            .shadow(
                color: Color.black.opacity(shadow ? 0.08 : 0),
                radius: shadow ? 18 : 0,
                x: 0,
                y: shadow ? 10 : 0
            )
    }
}
