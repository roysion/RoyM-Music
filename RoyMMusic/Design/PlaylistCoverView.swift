import SwiftUI

struct PlaylistCoverView: View {
    let tracks: [Track]
    var seed: String = "playlist"

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let side = min(width, height)
            let radius = min(28, max(12, side * 0.16))
            let gap: CGFloat = 2
            let cellWidth = max(1, (width - gap) / 2)
            let cellHeight = max(1, (height - gap) / 2)

            Group {
                if tracks.isEmpty {
                    emptyCover(side: side)
                } else if tracks.count == 1 {
                    ArtworkImage(track: tracks[0])
                        .frame(width: width, height: height)
                        .clipped()
                } else {
                    VStack(spacing: gap) {
                        HStack(spacing: gap) {
                            cell(0, width: cellWidth, height: cellHeight)
                            cell(1, width: cellWidth, height: cellHeight)
                        }
                        HStack(spacing: gap) {
                            cell(2, width: cellWidth, height: cellHeight)
                            cell(3, width: cellWidth, height: cellHeight)
                        }
                    }
                }
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8)
            }
            .shadow(color: Color.black.opacity(0.18), radius: min(22, max(6, side * 0.07)), x: 0, y: 8)
        }
        .aspectRatio(1, contentMode: .fit)
    }

    private func emptyCover(side: CGFloat) -> some View {
        let colors = ArtworkPalette.colors(for: seed)
        return ZStack {
            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)

            Circle()
                .fill(Color.white.opacity(0.14))
                .frame(width: side * 0.8, height: side * 0.8)
                .blur(radius: side * 0.12)
                .offset(x: side * 0.22, y: -side * 0.22)

            Circle()
                .strokeBorder(Color.white.opacity(0.22), lineWidth: max(1, side * 0.008))
                .frame(width: side * 0.62, height: side * 0.62)
                .offset(x: -side * 0.16, y: side * 0.2)

            Image(systemName: "music.note.list")
                .font(.system(size: max(18, side * 0.26), weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.92))
                .shadow(color: Color.black.opacity(0.16), radius: 8, x: 0, y: 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func cell(_ index: Int, width: CGFloat, height: CGFloat) -> some View {
        if index < tracks.count {
            ArtworkImage(track: tracks[index])
                .frame(width: width, height: height)
                .clipped()
        } else {
            ArtworkPlaceholder(seed: "\(seed)-\(index)")
                .frame(width: width, height: height)
                .clipped()
        }
    }
}
