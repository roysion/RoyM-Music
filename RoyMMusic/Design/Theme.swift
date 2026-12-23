import SwiftUI
import UIKit
import Foundation
import Combine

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
    static let backgroundLight: UInt32 = 0xF5F2ED
    static let backgroundDark: UInt32 = 0x07070C
    static let background = Color.adaptive(light: backgroundLight, dark: backgroundDark)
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
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { proxy in
            let backdrop = AuroraBackdropCache.image(
                for: proxy.size,
                accent: settings.settings.accent,
                isDark: colorScheme == .dark
            )
            ZStack {
                LXPalette.background
                if let backdrop {
                    Image(uiImage: backdrop)
                        .resizable()
                        .interpolation(.medium)
                        .scaledToFill()
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Renders the aurora once per size/accent/appearance and reuses the bitmap.
/// The previous implementation animated three full-screen radial gradients
/// forever, forcing every mounted background (the root plus sheets) to redraw
/// at 60 fps. A static bitmap costs nothing while scrolling or updating tabs.
private enum AuroraBackdropCache {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 4
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    static func image(for size: CGSize, accent: AccentTheme, isDark: Bool) -> UIImage? {
        guard size.width > 1, size.height > 1 else { return nil }
        // Soft gradients do not need point-accurate bitmaps. A coarse grid keeps
        // the cache small even while a sheet animates its bounds.
        let width = max(8, (size.width / 8).rounded() * 8)
        let height = max(8, (size.height / 8).rounded() * 8)
        let key = "\(Int(width))x\(Int(height))-\(isDark ? 1 : 0)-\(accent.startHex)-\(accent.endHex)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let image = render(
            width: width,
            height: height,
            accent: accent,
            isDark: isDark
        ) else {
            return nil
        }
        cache.setObject(image, forKey: key, cost: image.auroraPixelCost)
        return image
    }

    private static func render(
        width: CGFloat,
        height: CGFloat,
        accent: AccentTheme,
        isDark: Bool
    ) -> UIImage? {
        let size = CGSize(width: width, height: height)
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        // Keep a crisp-enough bitmap (up to 2x, ~1536 px on the long edge)
        // without allocating a full 3x full-screen image for every sheet.
        format.scale = min(2, 1536 / max(width, height))
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { context in
            let cgContext = context.cgContext
            let base = UIColor(
                hex: isDark ? LXPalette.backgroundDark : LXPalette.backgroundLight
            )
            cgContext.setFillColor(base.cgColor)
            cgContext.fill(CGRect(origin: .zero, size: size))

            drawGlow(
                in: cgContext,
                center: CGPoint(x: width * 0.38, y: height * 0.30),
                radius: width * 0.50,
                color: UIColor(Color(hex: accent.startHex)),
                peakOpacity: 0.30,
                midOpacity: 0.12
            )
            drawGlow(
                in: cgContext,
                center: CGPoint(x: width * 0.68, y: height * 0.34),
                radius: width * 0.45,
                color: UIColor(Color(hex: accent.endHex)),
                peakOpacity: 0.26,
                midOpacity: 0.10
            )
            drawGlow(
                in: cgContext,
                center: CGPoint(x: width * 0.28, y: height * 0.92),
                radius: width * 0.40,
                color: UIColor(hex: 0x38BDF8),
                peakOpacity: 0.16,
                midOpacity: 0.06
            )
        }
    }

    private static func drawGlow(
        in context: CGContext,
        center: CGPoint,
        radius: CGFloat,
        color: UIColor,
        peakOpacity: CGFloat,
        midOpacity: CGFloat
    ) {
        let colors = [
            color.withAlphaComponent(peakOpacity).cgColor,
            color.withAlphaComponent(midOpacity).cgColor,
            color.withAlphaComponent(0).cgColor
        ] as CFArray
        let locations: [CGFloat] = [0, 0.5, 1]
        guard let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: colors,
            locations: locations
        ) else { return }
        context.drawRadialGradient(
            gradient,
            startCenter: center,
            startRadius: 0,
            endCenter: center,
            endRadius: radius,
            options: []
        )
    }
}

private extension UIImage {
    var auroraPixelCost: Int {
        if let cgImage {
            return cgImage.bytesPerRow * cgImage.height
        }
        return Int(size.width * scale * size.height * scale * 4)
    }
}

/// Central motion policy for decorative animation. Reduce Motion (including
/// the `-uiTestsDisableAnimations` switch) always wins; Low Power Mode also
/// suppresses nonessential motion such as carousel auto-advance, skeleton
/// pulses, press scaling and ambient loop animations. Transitions that explain
/// navigation or playback state are left to the individual call site.
enum MotionPolicy {
    /// Reduce Motion from the system accessibility setting or UI tests.
    static var reduceMotion: Bool {
        UIAccessibility.isReduceMotionEnabled || uiTestsDisableAnimations
    }

    static var isLowPowerModeEnabled: Bool {
        ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    /// True when decorative motion should fall back to its static state.
    static var reducesDecorativeMotion: Bool {
        reduceMotion || isLowPowerModeEnabled
    }

    /// Variant for views that already observe `accessibilityReduceMotion` and
    /// Low Power Mode through the environment/monitor, so they stay reactive.
    static func reducesDecorativeMotion(
        systemReduceMotion: Bool,
        lowPowerMode: Bool
    ) -> Bool {
        systemReduceMotion || lowPowerMode || uiTestsDisableAnimations
    }

    private static var uiTestsDisableAnimations: Bool {
        ProcessInfo.processInfo.arguments.contains("-uiTestsDisableAnimations")
    }
}

/// Publishes Low Power Mode changes to mounted views. `ProcessInfo` itself is
/// not observable, so this mirrors the notification on the main queue and keeps
/// the latest value only.
final class LowPowerModeMonitor: ObservableObject {
    static let shared = LowPowerModeMonitor()

    @Published private(set) var isEnabled: Bool

    private init() {
        isEnabled = ProcessInfo.processInfo.isLowPowerModeEnabled
        NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refresh()
        }
    }

    private func refresh() {
        let current = ProcessInfo.processInfo.isLowPowerModeEnabled
        if current != isEnabled {
            isEnabled = current
        }
    }
}

struct PressableButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.97

    private var reduceMotion: Bool {
        MotionPolicy.reducesDecorativeMotion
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

private struct DecorativePulseModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @ObservedObject private var lowPower = LowPowerModeMonitor.shared
    @State private var pulse = false

    let lowOpacity: Double
    let highOpacity: Double
    let duration: Double

    private var allowsMotion: Bool {
        !MotionPolicy.reducesDecorativeMotion(
            systemReduceMotion: systemReduceMotion,
            lowPowerMode: lowPower.isEnabled
        )
    }

    func body(content: Content) -> some View {
        content
            .opacity(pulse && allowsMotion ? lowOpacity : highOpacity)
            .task(id: allowsMotion) {
                guard allowsMotion else {
                    pulse = false
                    return
                }
                // A cancellable loop instead of `repeatForever` so toggling Low
                // Power Mode or Reduce Motion stops the pulse immediately.
                while !Task.isCancelled {
                    withAnimation(.easeInOut(duration: duration)) {
                        pulse.toggle()
                    }
                    do {
                        try await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
                    } catch {
                        return
                    }
                }
            }
    }
}

extension View {
    /// Opacity pulse for loading skeletons. Falls back to a static appearance
    /// under Reduce Motion, Low Power Mode, or `-uiTestsDisableAnimations`.
    func lxDecorativePulse(
        lowOpacity: Double = 0.55,
        highOpacity: Double = 0.95,
        duration: Double = 0.9
    ) -> some View {
        modifier(
            DecorativePulseModifier(
                lowOpacity: lowOpacity,
                highOpacity: highOpacity,
                duration: duration
            )
        )
    }
}

enum Haptic {
    private static let lightGenerator = UIImpactFeedbackGenerator(style: .light)
    private static let mediumGenerator = UIImpactFeedbackGenerator(style: .medium)
    private static let selectionGenerator = UISelectionFeedbackGenerator()
    private static let notificationGenerator = UINotificationFeedbackGenerator()

    static func light() {
        lightGenerator.prepare()
        lightGenerator.impactOccurred()
    }

    static func medium() {
        mediumGenerator.prepare()
        mediumGenerator.impactOccurred()
    }

    static func selection() {
        selectionGenerator.prepare()
        selectionGenerator.selectionChanged()
    }

    static func success() {
        notificationGenerator.prepare()
        notificationGenerator.notificationOccurred(.success)
    }

    static func warning() {
        notificationGenerator.prepare()
        notificationGenerator.notificationOccurred(.warning)
    }
}

extension View {
    /// A translucent, hairline-bordered card used throughout the app.
    func lxGlass(radius: CGFloat = 26, shadow: Bool = true) -> some View {
        self
            .background {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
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
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
            }
            .shadow(
                color: Color.black.opacity(shadow ? 0.08 : 0),
                radius: shadow ? 16 : 0,
                x: 0,
                y: shadow ? 8 : 0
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
                color: Color.black.opacity(shadow ? 0.07 : 0),
                radius: shadow ? 14 : 0,
                x: 0,
                y: shadow ? 8 : 0
            )
    }
}
