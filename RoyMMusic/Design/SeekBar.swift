import SwiftUI

/// A custom draggable seek bar. The binding is updated continuously while dragging;
/// the owner performs the actual seek when `onEditingChanged(false)` fires.
struct SeekBar: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var onEditingChanged: (Bool) -> Void

    @EnvironmentObject private var settings: SettingsStore
    @State private var isDragging = false

    private var fraction: CGFloat {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return CGFloat(min(max((value - range.lowerBound) / span, 0), 1))
    }

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let knobSize: CGFloat = 13
            let offset = max(0, min(width - knobSize, width * fraction - knobSize / 2))

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.18))
                    .frame(height: 4)

                Capsule()
                    .fill(settings.settings.accent.gradient)
                    .frame(width: max(4, width * fraction), height: 4)

                Circle()
                    .fill(Color.white)
                    .frame(width: knobSize, height: knobSize)
                    .shadow(color: Color.black.opacity(0.25), radius: 4, x: 0, y: 2)
                    .offset(x: offset)
                    .scaleEffect(isDragging ? 1.18 : 1)
                    .animation(.easeOut(duration: 0.16), value: isDragging)
            }
            .frame(width: width, height: proxy.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        if !isDragging {
                            isDragging = true
                            onEditingChanged(true)
                        }
                        updateValue(atX: gesture.location.x, width: width)
                    }
                    .onEnded { gesture in
                        updateValue(atX: gesture.location.x, width: width)
                        isDragging = false
                        onEditingChanged(false)
                    }
            )
        }
        .frame(height: 26)
        .accessibilityElement()
        .accessibilityLabel("播放进度")
        .accessibilityValue(value.lxClock)
    }

    private func updateValue(atX x: CGFloat, width: CGFloat) {
        let progress = Double(min(max(x / width, 0), 1))
        value = range.lowerBound + progress * (range.upperBound - range.lowerBound)
    }
}
