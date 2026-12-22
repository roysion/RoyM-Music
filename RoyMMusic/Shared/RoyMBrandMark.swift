import SwiftUI

/// The RoyM brand palette (cyan → violet → pink), shared by the app and the
/// widget extension. Kept free of app-only types so both targets can compile
/// this file.
enum RoyMBrand {
    static let colors: [Color] = [
        Color(red: 56.0 / 255.0, green: 189.0 / 255.0, blue: 248.0 / 255.0),
        Color(red: 139.0 / 255.0, green: 92.0 / 255.0, blue: 246.0 / 255.0),
        Color(red: 244.0 / 255.0, green: 114.0 / 255.0, blue: 182.0 / 255.0)
    ]

    static var gradient: LinearGradient {
        LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// Vector rendition of the RoyM wordmark. The app's `BrandMark` artwork and
/// the app icon are rendered from the same geometry (R stem/bowl/leg, vinyl
/// record "o", V "y" with descender, V-joined "M"), so the mark stays crisp at
/// every size and can be used inside the widget extension, which has no access
/// to the app's asset catalog.
///
/// The artwork fills the available space with aspect-fit sampling, so callers
/// only need to set a frame (roughly 2.85:1 for the wordmark alone).
struct RoyMBrandWordmark: View {
    var glow: Bool = true

    var body: some View {
        Canvas { context, size in
            // Design-space bounds of the wordmark strokes, including the
            // round stroke caps (see Scripts/generate_demo_assets.py).
            let design = CGRect(x: 63, y: 396, width: 898, height: 315)
            let scale = min(size.width / design.width, size.height / design.height)
            guard scale > 0 else { return }

            let originX = (size.width - design.width * scale) / 2 - design.minX * scale
            let originY = (size.height - design.height * scale) / 2 - design.minY * scale

            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: x * scale + originX, y: y * scale + originY)
            }

            func ellipseRect(centerX: CGFloat, centerY: CGFloat, radius: CGFloat) -> CGRect {
                let center = point(centerX, centerY)
                let scaledRadius = radius * scale
                return CGRect(
                    x: center.x - scaledRadius,
                    y: center.y - scaledRadius,
                    width: scaledRadius * 2,
                    height: scaledRadius * 2
                )
            }

            let shading = GraphicsContext.Shading.linearGradient(
                Gradient(colors: RoyMBrand.colors),
                startPoint: point(design.minX, design.minY),
                endPoint: point(design.maxX, design.maxY)
            )

            func stroke(_ points: [CGPoint], width: CGFloat) {
                guard let first = points.first else { return }
                var path = Path()
                path.move(to: first)
                for point in points.dropFirst() {
                    path.addLine(to: point)
                }
                context.stroke(
                    path,
                    with: shading,
                    style: StrokeStyle(
                        lineWidth: width * scale,
                        lineCap: .round,
                        lineJoin: .round
                    )
                )
            }

            func arc(
                centerX: CGFloat,
                centerY: CGFloat,
                radius: CGFloat,
                from startAngle: Double,
                to endAngle: Double,
                steps: Int = 44
            ) -> [CGPoint] {
                (0...steps).map { index in
                    let progress = Double(index) / Double(steps)
                    let angle = (startAngle + (endAngle - startAngle) * progress) * Double.pi / 180.0
                    return point(
                        centerX + radius * CGFloat(cos(angle)),
                        centerY + radius * CGFloat(sin(angle))
                    )
                }
            }

            func disc(centerX: CGFloat, centerY: CGFloat, radius: CGFloat) {
                context.fill(
                    Path(ellipseIn: ellipseRect(centerX: centerX, centerY: centerY, radius: radius)),
                    with: shading
                )
            }

            // R: stem, top bar, rounded bowl, bottom bar and diagonal leg.
            stroke([point(91, 600), point(91, 424)], width: 56)
            stroke([point(91, 424), point(171, 424)], width: 56)
            stroke(arc(centerX: 171, centerY: 482, radius: 58, from: -90, to: 90), width: 56)
            stroke([point(171, 540), point(91, 540)], width: 56)
            stroke([point(211, 542), point(285, 600)], width: 56)

            // o: a vinyl record — ring with a transparent hole and a label dot.
            var ring = Path()
            ring.addEllipse(in: ellipseRect(centerX: 435, centerY: 536, radius: 92))
            ring.addEllipse(in: ellipseRect(centerX: 435, centerY: 536, radius: 38))
            context.fill(ring, with: shading, style: FillStyle(eoFill: true))
            disc(centerX: 435, centerY: 536, radius: 14)

            // y: V shape with a straight descender.
            stroke([point(582, 470), point(640, 574)], width: 54)
            stroke([point(698, 470), point(640, 574)], width: 54)
            stroke([point(640, 574), point(640, 684)], width: 54)

            // M: two stems joined by a centre V.
            stroke([point(781, 600), point(781, 424)], width: 56)
            stroke([point(781, 424), point(857, 538)], width: 56)
            stroke([point(857, 538), point(933, 424)], width: 56)
            stroke([point(933, 424), point(933, 600)], width: 56)
        }
        .shadow(
            color: glow ? RoyMBrand.colors[1].opacity(0.45) : Color.clear,
            radius: glow ? 3 : 0
        )
    }
}
