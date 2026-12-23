import SwiftUI
import UIKit

/// A 4:5 dark, branded card for a single song. Rendered to a `UIImage` by
/// `ShareCardPresenter` and offered through `UIActivityViewController`.
///
/// The view is deliberately environment-independent (no `@EnvironmentObject`);
/// it only receives a resolved cover image, so it can be rendered off-hierarchy
/// with `ImageRenderer`. `cover == nil` uses a branded gradient placeholder
/// instead of blocking the share menu on a network fetch.
struct ShareCardView: View {
    static let size = CGSize(width: 360, height: 480)

    let track: Track
    let cover: UIImage?

    var body: some View {
        ZStack {
            background

            VStack(spacing: 0) {
                header
                    .padding(.top, 22)

                Spacer(minLength: 10)

                coverArt

                Spacer(minLength: 14)

                titleBlock

                Spacer(minLength: 10)

                footer
                    .padding(.bottom, 20)
            }
            .padding(.horizontal, 26)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipped()
        .environment(\.colorScheme, .dark)
    }

    // MARK: - Sections

    private var background: some View {
        ZStack {
            LinearGradient(
                colors: [Color(hex: "#070912"), Color(hex: "#121026")],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            Circle()
                .fill(RoyMBrand.colors[0].opacity(0.22))
                .frame(width: 260, height: 260)
                .blur(radius: 82)
                .offset(x: -140, y: -170)

            Circle()
                .fill(RoyMBrand.colors[2].opacity(0.18))
                .frame(width: 280, height: 280)
                .blur(radius: 92)
                .offset(x: 155, y: 195)

            Circle()
                .fill(RoyMBrand.colors[1].opacity(0.16))
                .frame(width: 220, height: 220)
                .blur(radius: 72)
                .offset(x: 120, y: -150)
        }
        .overlay(alignment: .top) {
            Rectangle()
                .fill(RoyMBrand.gradient)
                .frame(height: 3)
                .opacity(0.85)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image("BrandMark")
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 34, height: 34)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8)
                }

            VStack(alignment: .leading, spacing: 1) {
                Text("RoyM音乐")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Text("把喜欢的音乐留在身边")
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.5))
            }

            Spacer(minLength: 6)

            Text("MUSIC CARD")
                .font(.system(size: 8, weight: .heavy, design: .rounded))
                .tracking(1.8)
                .foregroundStyle(Color.white.opacity(0.42))
        }
        .accessibilityElement(children: .combine)
    }

    private var coverArt: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 34, style: .continuous)
                .fill(RoyMBrand.gradient)
                .frame(width: 248, height: 248)
                .blur(radius: 16)
                .opacity(0.42)

            Group {
                if let cover {
                    Image(uiImage: cover)
                        .resizable()
                        .scaledToFill()
                } else {
                    ShareCardPlaceholder(seed: track.identityKey)
                }
            }
            .frame(width: 236, height: 236)
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
            }
            .shadow(color: Color.black.opacity(0.5), radius: 26, x: 0, y: 18)
        }
        .accessibilityLabel(
            cover == nil
                ? String(localized: "封面占位图")
                : String(localized: "专辑封面")
        )
    }

    private var titleBlock: some View {
        VStack(spacing: 5) {
            Text(track.title)
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.75)
                .fixedSize(horizontal: false, vertical: true)

            Text(track.artist)
                .font(.system(size: 14, weight: .medium, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.62))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Text("由 RoyM音乐生成")
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.42))

            Spacer(minLength: 6)

            RoyMBrandWordmark(glow: false)
                .frame(width: 52, height: 19)
                .opacity(0.9)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("由 RoyM音乐生成")
    }
}

/// Gradient cover stand-in that keeps the card attractive even when the
/// remote cover is not cached and no local/downloaded artwork exists.
private struct ShareCardPlaceholder: View {
    let seed: String

    var body: some View {
        let colors = ArtworkPalette.colors(for: seed)
        ZStack {
            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)

            Circle()
                .fill(Color.white.opacity(0.16))
                .frame(width: 170, height: 170)
                .blur(radius: 34)
                .offset(x: 72, y: -62)

            Circle()
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                .frame(width: 128, height: 128)
                .offset(x: -54, y: 58)

            Image("BrandMark")
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 116, height: 116)
                .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                .shadow(color: Color.black.opacity(0.28), radius: 16, x: 0, y: 9)
                .opacity(0.96)
        }
    }
}
