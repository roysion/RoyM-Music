import Foundation

/// Turns a short mono PCM window into 16 logarithmically spaced spectrum
/// levels in the 0...1 range.
///
/// The analyzer is intentionally tiny and allocation-light because it runs on
/// the control thread at a UI-friendly rate (the audio callback only writes
/// raw samples into a ring buffer). It uses 16 Goertzel detectors rather than
/// a full FFT, which keeps the implementation dependency-free and cheap enough
/// for ~20 Hz updates.
struct AudioVisualizerAnalyzer {
    static let bandCount = 16
    static let sampleCount = 1_024

    let sampleRate: Double
    private let frequencies: [Double]
    private let window: [Float]

    init(sampleRate: Double) {
        let rate = sampleRate.isFinite && sampleRate > 0 ? sampleRate : 44_100
        self.sampleRate = rate

        let minimumFrequency = 45.0
        let maximumFrequency = min(14_000.0, rate * 0.45)
        var frequencies: [Double] = []
        frequencies.reserveCapacity(Self.bandCount)
        if Self.bandCount > 1 {
            let ratio = pow(maximumFrequency / minimumFrequency, 1.0 / Double(Self.bandCount - 1))
            for index in 0..<Self.bandCount {
                // Clamp so that every detector stays below Nyquist even for
                // unusual (very low) sample rates.
                frequencies.append(min(minimumFrequency * pow(ratio, Double(index)), rate * 0.45))
            }
        } else {
            frequencies.append(minimumFrequency)
        }
        self.frequencies = frequencies

        var window = [Float](repeating: 0, count: Self.sampleCount)
        let denominator = Float(Self.sampleCount - 1)
        for index in 0..<Self.sampleCount {
            window[index] = 0.5 - 0.5 * cosf(2 * Float.pi * Float(index) / denominator)
        }
        self.window = window
    }

    /// - Parameter samples: Mono samples in chronological order. The most
    ///   recent `sampleCount` samples are analyzed.
    /// - Returns: `bandCount` levels in 0...1.
    func levels(from samples: [Float]) -> [Float] {
        guard samples.count >= 64 else {
            return [Float](repeating: 0, count: Self.bandCount)
        }

        let count = min(samples.count, Self.sampleCount)
        let start = samples.count - count
        let windowOffset = Self.sampleCount - count

        var windowed = [Float](repeating: 0, count: count)
        for index in 0..<count {
            windowed[index] = samples[start + index] * window[windowOffset + index]
        }

        var result = [Float](repeating: 0, count: Self.bandCount)
        let rate = Float(sampleRate)
        let amplitudeScale = 4 / Float(count)

        for (band, frequency) in frequencies.enumerated() {
            let omega = 2 * Float.pi * Float(frequency) / rate
            let coefficient = 2 * cosf(omega)
            var s1: Float = 0
            var s2: Float = 0
            for sample in windowed {
                let s0 = sample + coefficient * s1 - s2
                s2 = s1
                s1 = s0
            }
            let power = max(0, s1 * s1 + s2 * s2 - coefficient * s1 * s2)
            let amplitude = sqrtf(power) * amplitudeScale
            let decibels = 20 * log10f(max(amplitude, 0.000_001))
            // Map approximately -60 dBFS...0 dBFS onto 0...1.
            let normalized = (decibels + 60) / 60
            result[band] = min(max(normalized, 0), 1)
        }
        return result
    }
}
