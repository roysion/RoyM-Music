import Foundation
import AVFoundation
import AudioToolbox
import CoreMedia
import MediaToolbox
import os

// MARK: - DSP value types

enum AudioDSPConstants {
    static let maxBands = 5
    static let maxChannels = 2
    static let bandFrequencies: [Float] = [80, 250, 1_000, 3_000, 8_000]
    static let bandQ: Float = 0.9
    /// Fixed cross-feed delay used by custom-mode 3D/surround. The workbench
    /// exposes only the mix amount; the delay matches the "3D 环绕" preset.
    static let workbenchSurroundDelayMilliseconds: Float = 11

    /// Delay lengths (in milliseconds) for the two stereo reverb channels.
    /// Order: four comb filters for channel 0, four for channel 1, then two
    /// all-pass filters per channel (8 + 4 = 12 buffers).
    static let reverbCombMilliseconds: [Float] = [29.7, 37.1, 41.1, 43.7, 31.1, 38.9, 42.9, 45.5]
    static let reverbAllpassMilliseconds: [Float] = [5.0, 1.7, 5.3, 1.9]
    static let reverbCombCount = 8
    static let reverbTotalBufferCount = 12

    // These scalars are read inside the render callback. Computed properties
    // have no lazily-initialized global storage, so reading them can never
    // trigger an allocation on the audio thread.
    static var reverbCombFeedback: Float { 0.5 }
    static var reverbDamping: Float { 0.25 }
    static var reverbAllpassFeedback: Float { 0.5 }
    static var outputLimiterThreshold: Float { 0.92 }
    static var outputLimiterCeiling: Float { 0.985 }
}

struct BiquadCoefficients {
    var b0: Float = 1
    var b1: Float = 0
    var b2: Float = 0
    var a1: Float = 0
    var a2: Float = 0

    /// RBJ peaking EQ. A gain of 0 dB yields an identity filter.
    static func peaking(frequency: Float, gainDecibels: Float, q: Float, sampleRate: Float) -> BiquadCoefficients {
        let safeRate = max(sampleRate, 8_000)
        let nyquist = safeRate * 0.5
        let f = min(max(frequency, 20), nyquist * 0.9)
        let amplitude = powf(10, gainDecibels / 40)
        let omega = 2 * Float.pi * f / safeRate
        let cosine = cosf(omega)
        let alpha = sinf(omega) / (2 * max(q, 0.1))
        let a0 = 1 + alpha / amplitude
        return BiquadCoefficients(
            b0: (1 + alpha * amplitude) / a0,
            b1: (-2 * cosine) / a0,
            b2: (1 - alpha * amplitude) / a0,
            a1: (-2 * cosine) / a0,
            a2: (1 - alpha / amplitude) / a0
        )
    }
}

struct BiquadState {
    var z1: Float = 0
    var z2: Float = 0
}

struct AudioDSPConfiguration {
    var bypass: Bool = true
    var bandCount: Int = 0
    var outputTrim: Float = 1
    /// Linear preamp gain from the custom workbench. Multiplied into the
    /// output trim, so the existing normalization/limiter stage still guards
    /// the result. Stays 1 for fixed presets.
    var preampGain: Float = 1
    var reverbMix: Float = 0
    var surroundMix: Float = 0
    var surroundDelaySamples: Int = 0
    var normalizationEnabled: Bool = false
    var visualizerEnabled: Bool = false
}

/// Per-preset tone curve + effects amounts. Only ever evaluated on the control
/// thread (never in the audio render callback).
private struct AudioEffectProfile {
    let gains: [Float]
    let reverbMix: Float
    let surroundMix: Float
    let surroundDelayMilliseconds: Float
    let outputTrim: Float

    static func profile(for preset: AudioEffectPreset) -> AudioEffectProfile? {
        switch preset {
        case .off:
            return nil
        case .custom:
            // Custom mode is driven by `AudioWorkbenchValues`, not a fixed
            // template. It is resolved in `recomputeConfigurationLocked()`.
            return nil
        case .standard:
            return AudioEffectProfile(
                gains: [2.5, 0.0, 0.0, 2.5, 3.5],
                reverbMix: 0,
                surroundMix: 0,
                surroundDelayMilliseconds: 0,
                outputTrim: 0.97
            )
        case .pop:
            return AudioEffectProfile(
                gains: [4.5, -1.5, 1.0, 3.5, 3.0],
                reverbMix: 0,
                surroundMix: 0,
                surroundDelayMilliseconds: 0,
                outputTrim: 0.95
            )
        case .rock:
            return AudioEffectProfile(
                gains: [5.0, -2.0, 2.0, 4.0, 4.0],
                reverbMix: 0,
                surroundMix: 0,
                surroundDelayMilliseconds: 0,
                outputTrim: 0.94
            )
        case .vocal:
            return AudioEffectProfile(
                gains: [-6.0, -2.0, 1.0, 6.0, 3.0],
                reverbMix: 0,
                surroundMix: 0,
                surroundDelayMilliseconds: 0,
                outputTrim: 0.95
            )
        case .bass:
            return AudioEffectProfile(
                gains: [8.5, 3.0, -1.5, 0.0, -1.0],
                reverbMix: 0,
                surroundMix: 0,
                surroundDelayMilliseconds: 0,
                outputTrim: 0.90
            )
        case .live:
            return AudioEffectProfile(
                gains: [-1.0, 0.0, 1.0, 1.5, 0.5],
                reverbMix: 0.24,
                surroundMix: 0,
                surroundDelayMilliseconds: 0,
                outputTrim: 0.95
            )
        case .surround:
            return AudioEffectProfile(
                gains: [0.0, 0.0, 0.0, 1.0, 1.0],
                reverbMix: 0.16,
                surroundMix: 0.40,
                surroundDelayMilliseconds: 11,
                outputTrim: 0.94
            )
        }
    }
}

// MARK: - Realtime-safe processing context

/// Owns all DSP state for one `AVPlayerItem`.
///
/// Threading contract:
/// - `update(preset:normalizationEnabled:visualizerEnabled:)` and
///   `visualizerSampleRate` are called on the control/main thread.
/// - `prepare` / `unprepare` are invoked from the audio tap lifecycle.
/// - `process` is invoked from the audio render callback. It never allocates,
///   never dispatches, and only ever *tries* to acquire locks. All buffers are
///   allocated in `prepare`.
final class AudioDSPContext {
    // Locks are heap allocated so the render callback never needs an `inout`
    // exclusivity access to a class property.
    private let configLock: UnsafeMutablePointer<os_unfair_lock_s>
    private let visualizerLock: UnsafeMutablePointer<os_unfair_lock_s>

    // Control-thread state, guarded by `configLock`.
    private var sampleRate: Double = 44_100
    private var pendingPreset: AudioEffectPreset = .off
    private var pendingIntensity: Float = 1
    private var pendingWorkbench: AudioWorkbenchValues = .flat
    private var pendingWorkbenchBypassed = false
    private var pendingNormalization = false
    private var pendingVisualizer = false
    private var pendingConfiguration = AudioDSPConfiguration()

    /// Coefficients filled by the control thread, guarded by `configLock`.
    private let pendingBands: UnsafeMutablePointer<BiquadCoefficients>
    /// Coefficients currently used by the audio thread. Written by the audio
    /// thread while it holds `configLock`; read by the audio thread.
    private let audioBands: UnsafeMutablePointer<BiquadCoefficients>
    /// Last configuration snapshot the audio thread copied.
    private var audioConfiguration = AudioDSPConfiguration()

    // Audio format, set in `prepare` before processing starts.
    private var isPrepared = false
    private var isProcessable = false
    private var isInterleaved = true
    private var channelCount = 0

    // Preallocated DSP state.
    private var eqStates: UnsafeMutablePointer<BiquadState>?
    private var reverbBuffers: UnsafeMutablePointer<UnsafeMutablePointer<Float>>?
    private var reverbLengths: UnsafeMutablePointer<Int>?
    private var reverbIndices: UnsafeMutablePointer<Int>?
    private var reverbDamp: UnsafeMutablePointer<Float>?
    private var surroundDelayBuffer: UnsafeMutablePointer<Float>?
    private var surroundDelayCapacity = 0
    private var surroundDelayIndex = 0
    private var activeSurroundDelayLength = 0
    private var currentNormalizationGain: Float = 1

    // Visualizer ring buffer, guarded by `visualizerLock` for readers.
    private let visualizerCapacity = 4_096
    private var visualizerRing: UnsafeMutablePointer<Float>?
    private var visualizerWriteIndex = 0

    init(
        preset: AudioEffectPreset,
        normalizationEnabled: Bool,
        visualizerEnabled: Bool,
        intensity: Float = 1,
        workbench: AudioWorkbenchValues = .flat,
        workbenchBypassed: Bool = false
    ) {
        configLock = UnsafeMutablePointer<os_unfair_lock_s>.allocate(capacity: 1)
        configLock.initialize(to: os_unfair_lock_s())
        visualizerLock = UnsafeMutablePointer<os_unfair_lock_s>.allocate(capacity: 1)
        visualizerLock.initialize(to: os_unfair_lock_s())

        pendingBands = UnsafeMutablePointer<BiquadCoefficients>.allocate(capacity: AudioDSPConstants.maxBands)
        pendingBands.initialize(repeating: BiquadCoefficients(), count: AudioDSPConstants.maxBands)
        audioBands = UnsafeMutablePointer<BiquadCoefficients>.allocate(capacity: AudioDSPConstants.maxBands)
        audioBands.initialize(repeating: BiquadCoefficients(), count: AudioDSPConstants.maxBands)

        pendingPreset = preset
        pendingIntensity = intensity
        pendingWorkbench = workbench.normalized
        pendingWorkbenchBypassed = workbenchBypassed
        pendingNormalization = normalizationEnabled
        pendingVisualizer = visualizerEnabled
        recomputeConfigurationLocked()
        audioConfiguration = pendingConfiguration
    }

    /// Convenience initializer for the app: reads every audio setting from
    /// `AppSettings`, including the custom workbench and A/B bypass.
    convenience init(settings: AppSettings, visualizerEnabled: Bool = false) {
        self.init(
            preset: settings.audioEffect,
            normalizationEnabled: settings.normalizationEnabled,
            visualizerEnabled: visualizerEnabled,
            intensity: Float(settings.audioEffectIntensity),
            workbench: settings.audioWorkbenchValues,
            workbenchBypassed: settings.audioWorkbenchBypassed
        )
    }

    deinit {
        isPrepared = false
        isProcessable = false
        freeDSPResources()
        freeVisualizerRing()
        pendingBands.deinitialize(count: AudioDSPConstants.maxBands)
        pendingBands.deallocate()
        audioBands.deinitialize(count: AudioDSPConstants.maxBands)
        audioBands.deallocate()
        configLock.deinitialize(count: 1)
        configLock.deallocate()
        visualizerLock.deinitialize(count: 1)
        visualizerLock.deallocate()
    }

    // MARK: Control thread

    func update(
        preset: AudioEffectPreset,
        normalizationEnabled: Bool,
        visualizerEnabled: Bool,
        intensity: Float = 1,
        workbench: AudioWorkbenchValues = .flat,
        workbenchBypassed: Bool = false
    ) {
        os_unfair_lock_lock(configLock)
        pendingPreset = preset
        pendingIntensity = intensity
        pendingWorkbench = workbench.normalized
        pendingWorkbenchBypassed = workbenchBypassed
        pendingNormalization = normalizationEnabled
        pendingVisualizer = visualizerEnabled
        recomputeConfigurationLocked()
        os_unfair_lock_unlock(configLock)
    }

    /// Convenience update that mirrors the whole audio-related portion of
    /// `AppSettings`. Call this from the settings sink in `PlaybackController`.
    func update(settings: AppSettings, visualizerEnabled: Bool = false) {
        update(
            preset: settings.audioEffect,
            normalizationEnabled: settings.normalizationEnabled,
            visualizerEnabled: visualizerEnabled,
            intensity: Float(settings.audioEffectIntensity),
            workbench: settings.audioWorkbenchValues,
            workbenchBypassed: settings.audioWorkbenchBypassed
        )
    }

    /// Sample rate used for the visualizer analysis (read by the control thread).
    var visualizerSampleRate: Double {
        os_unfair_lock_lock(configLock)
        let rate = sampleRate
        os_unfair_lock_unlock(configLock)
        return rate
    }

    /// Copies the most recent mono visualizer samples in chronological order.
    /// Called from the control thread; the audio thread only ever tries this lock.
    func copyLatestVisualizerSamples(count: Int) -> [Float] {
        let take = min(max(count, 0), visualizerCapacity)
        guard take > 0 else { return [] }
        var result = [Float](repeating: 0, count: take)
        os_unfair_lock_lock(visualizerLock)
        if let ring = visualizerRing {
            var index = visualizerWriteIndex - take
            if index < 0 { index += visualizerCapacity }
            for offset in 0..<take {
                result[offset] = ring[index]
                index += 1
                if index == visualizerCapacity { index = 0 }
            }
        }
        os_unfair_lock_unlock(visualizerLock)
        return result
    }

    private func recomputeConfigurationLocked() {
        var config = AudioDSPConfiguration()
        for index in 0..<AudioDSPConstants.maxBands {
            pendingBands[index] = BiquadCoefficients()
        }
        let rate = Float(sampleRate)
        let strength = min(max(pendingIntensity, 0.25), 2.0)
        // Precedence, highest first:
        // 1. A/B bypass: skip every creative effect; normalization/limiter
        //    still run so the comparison does not simply get much louder.
        // 2. `.custom`: apply the workbench values (EQ adjusted by intensity,
        //    wet amounts adjusted by intensity, preamp applied as-is).
        // 3. Fixed presets: unchanged template behaviour, scaled by intensity.
        // 4. `.off`: true pass-through unless normalization is enabled.
        if !pendingWorkbenchBypassed, pendingPreset == .custom {
            let workbench = pendingWorkbench.normalized
            let bandCount = min(workbench.gains.count, AudioDSPConstants.maxBands)
            config.bypass = false
            config.bandCount = bandCount
            for index in 0..<bandCount {
                pendingBands[index] = BiquadCoefficients.peaking(
                    frequency: AudioDSPConstants.bandFrequencies[index],
                    gainDecibels: Float(workbench.gains[index]) * strength,
                    q: AudioDSPConstants.bandQ,
                    sampleRate: rate
                )
            }
            config.reverbMix = min(max(Float(workbench.reverbMix) * strength, 0), 0.50)
            config.surroundMix = min(max(Float(workbench.surroundMix) * strength, 0), 0.65)
            config.surroundDelaySamples = config.surroundMix > 0
                ? Int(rate * AudioDSPConstants.workbenchSurroundDelayMilliseconds / 1_000)
                : 0
            config.preampGain = powf(10, Float(workbench.preamp) / 20)
            config.outputTrim = 1
        } else if !pendingWorkbenchBypassed,
                  let profile = AudioEffectProfile.profile(for: pendingPreset) {
            let bandCount = min(profile.gains.count, AudioDSPConstants.maxBands)
            config.bypass = false
            config.bandCount = bandCount
            for index in 0..<bandCount {
                pendingBands[index] = BiquadCoefficients.peaking(
                    frequency: AudioDSPConstants.bandFrequencies[index],
                    gainDecibels: profile.gains[index] * strength,
                    q: AudioDSPConstants.bandQ,
                    sampleRate: rate
                )
            }
            config.reverbMix = min(profile.reverbMix * strength, 0.50)
            config.surroundMix = min(profile.surroundMix * strength, 0.65)
            config.surroundDelaySamples = profile.surroundMix > 0
                ? Int(rate * profile.surroundDelayMilliseconds / 1_000)
                : 0
            config.outputTrim = profile.outputTrim
        }
        config.normalizationEnabled = pendingNormalization
        config.visualizerEnabled = pendingVisualizer
        pendingConfiguration = config
    }

    // MARK: Tap lifecycle

    /// Called from the tap prepare callback. Allocates every buffer the render
    /// callback will ever touch and resets all DSP state.
    func prepare(format: AudioStreamBasicDescription) {
        freeDSPResources()
        freeVisualizerRing()

        let rate = format.mSampleRate.isFinite && format.mSampleRate > 0 ? format.mSampleRate : 44_100
        let flags = format.mFormatFlags
        let isFloat32 = format.mFormatID == kAudioFormatLinearPCM
            && (flags & kAudioFormatFlagIsFloat) != 0
            && format.mBitsPerChannel == 32
        let channels = Int(format.mChannelsPerFrame)
        let processable = isFloat32 && channels >= 1 && channels <= AudioDSPConstants.maxChannels
        let nonInterleaved = (flags & kAudioFormatFlagIsNonInterleaved) != 0

        os_unfair_lock_lock(configLock)
        sampleRate = rate
        channelCount = channels
        isInterleaved = !nonInterleaved
        isProcessable = processable
        isPrepared = true
        recomputeConfigurationLocked()
        audioConfiguration = pendingConfiguration
        for index in 0..<AudioDSPConstants.maxBands {
            audioBands[index] = pendingBands[index]
        }
        os_unfair_lock_unlock(configLock)

        if audioConfiguration.visualizerEnabled {
            allocateVisualizerRing()
        }
        if processable {
            allocateDSPResources(sampleRate: rate)
        }
    }

    func unprepare() {
        os_unfair_lock_lock(configLock)
        isPrepared = false
        isProcessable = false
        os_unfair_lock_unlock(configLock)
        freeDSPResources()
        freeVisualizerRing()
    }

    // MARK: Allocation (tap prepare only)

    private func allocateVisualizerRing() {
        os_unfair_lock_lock(visualizerLock)
        let ring = UnsafeMutablePointer<Float>.allocate(capacity: visualizerCapacity)
        ring.initialize(repeating: 0, count: visualizerCapacity)
        visualizerRing = ring
        visualizerWriteIndex = 0
        os_unfair_lock_unlock(visualizerLock)
    }

    private func freeVisualizerRing() {
        os_unfair_lock_lock(visualizerLock)
        if let ring = visualizerRing {
            ring.deinitialize(count: visualizerCapacity)
            ring.deallocate()
        }
        visualizerRing = nil
        visualizerWriteIndex = 0
        os_unfair_lock_unlock(visualizerLock)
    }

    private func allocateDSPResources(sampleRate: Double) {
        let stateCount = AudioDSPConstants.maxChannels * AudioDSPConstants.maxBands
        let states = UnsafeMutablePointer<BiquadState>.allocate(capacity: stateCount)
        states.initialize(repeating: BiquadState(), count: stateCount)
        eqStates = states

        let combMilliseconds = AudioDSPConstants.reverbCombMilliseconds
        let allpassMilliseconds = AudioDSPConstants.reverbAllpassMilliseconds
        let totalBuffers = AudioDSPConstants.reverbTotalBufferCount
        let buffers = UnsafeMutablePointer<UnsafeMutablePointer<Float>>.allocate(capacity: totalBuffers)
        let lengths = UnsafeMutablePointer<Int>.allocate(capacity: totalBuffers)
        let indices = UnsafeMutablePointer<Int>.allocate(capacity: totalBuffers)
        let damp = UnsafeMutablePointer<Float>.allocate(capacity: AudioDSPConstants.reverbCombCount)
        damp.initialize(repeating: 0, count: AudioDSPConstants.reverbCombCount)
        let rate = Float(sampleRate)
        for index in 0..<totalBuffers {
            let milliseconds = index < AudioDSPConstants.reverbCombCount
                ? combMilliseconds[index]
                : allpassMilliseconds[index - AudioDSPConstants.reverbCombCount]
            let length = max(1, Int(milliseconds * rate / 1_000))
            let buffer = UnsafeMutablePointer<Float>.allocate(capacity: length)
            buffer.initialize(repeating: 0, count: length)
            buffers[index] = buffer
            lengths[index] = length
            indices[index] = 0
        }
        reverbBuffers = buffers
        reverbLengths = lengths
        reverbIndices = indices
        reverbDamp = damp

        // Reserve enough room for up to 40 ms of cross-feed delay per channel.
        let delayCapacity = max(1, Int(rate * 0.04))
        let delay = UnsafeMutablePointer<Float>.allocate(capacity: delayCapacity * 2)
        delay.initialize(repeating: 0, count: delayCapacity * 2)
        surroundDelayBuffer = delay
        surroundDelayCapacity = delayCapacity
        surroundDelayIndex = 0
        activeSurroundDelayLength = 0
        currentNormalizationGain = 1
    }

    private func freeDSPResources() {
        if let states = eqStates {
            states.deinitialize(count: AudioDSPConstants.maxChannels * AudioDSPConstants.maxBands)
            states.deallocate()
        }
        eqStates = nil

        if let buffers = reverbBuffers {
            if let lengths = reverbLengths {
                for index in 0..<AudioDSPConstants.reverbTotalBufferCount {
                    let buffer = buffers[index]
                    buffer.deinitialize(count: lengths[index])
                    buffer.deallocate()
                }
            }
            buffers.deallocate()
        }
        reverbBuffers = nil
        if let lengths = reverbLengths {
            lengths.deallocate()
        }
        reverbLengths = nil
        if let indices = reverbIndices {
            indices.deallocate()
        }
        reverbIndices = nil
        if let damp = reverbDamp {
            damp.deinitialize(count: AudioDSPConstants.reverbCombCount)
            damp.deallocate()
        }
        reverbDamp = nil

        if let delay = surroundDelayBuffer {
            delay.deinitialize(count: surroundDelayCapacity * 2)
            delay.deallocate()
        }
        surroundDelayBuffer = nil
        surroundDelayCapacity = 0
        surroundDelayIndex = 0
        activeSurroundDelayLength = 0
        currentNormalizationGain = 1
    }

    // MARK: Render callback

    /// In-place processing of one audio buffer. Real-time safe: no allocation,
    /// no Objective-C/Swift ARC-heavy work, no blocking locks.
    func process(bufferList: UnsafeMutablePointer<AudioBufferList>, frameCount: Int) {
        guard frameCount > 0, isPrepared, isProcessable else { return }

        var config = audioConfiguration
        if os_unfair_lock_trylock(configLock) {
            config = pendingConfiguration
            audioConfiguration = config
            for index in 0..<AudioDSPConstants.maxBands {
                audioBands[index] = pendingBands[index]
            }
            os_unfair_lock_unlock(configLock)
        }

        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        let channels = channelCount
        guard channels == 1 || channels == 2 else { return }

        let left: UnsafeMutablePointer<Float>
        var right: UnsafeMutablePointer<Float>?
        var stride = 1

        if isInterleaved {
            guard buffers.count >= 1,
                  let data = buffers[0].mData,
                  Int(buffers[0].mDataByteSize) >= frameCount * channels * MemoryLayout<Float>.size else {
                return
            }
            left = data.assumingMemoryBound(to: Float.self)
            if channels == 2 {
                right = left.advanced(by: 1)
                stride = 2
            }
        } else {
            guard buffers.count >= channels,
                  let data0 = buffers[0].mData,
                  Int(buffers[0].mDataByteSize) >= frameCount * MemoryLayout<Float>.size else {
                return
            }
            left = data0.assumingMemoryBound(to: Float.self)
            if channels == 2 {
                guard let data1 = buffers[1].mData,
                      Int(buffers[1].mDataByteSize) >= frameCount * MemoryLayout<Float>.size else {
                    return
                }
                right = data1.assumingMemoryBound(to: Float.self)
            }
        }

        // Try (never wait) to take the visualizer ring for this buffer.
        var ownsVisualizerLock = false
        if config.visualizerEnabled {
            if os_unfair_lock_trylock(visualizerLock) {
                ownsVisualizerLock = true
            }
        }

        // True pass-through when both the preset and normalization are off.
        if config.bypass && !config.normalizationEnabled {
            if ownsVisualizerLock {
                writeVisualizer(left: left, right: right, stride: stride, frames: frameCount)
                os_unfair_lock_unlock(visualizerLock)
            }
            return
        }

        let bandCount = config.bandCount
        let isStereo = right != nil
        let rightPointer = right ?? left
        let hasSurround = config.surroundMix > 0
            && right != nil
            && surroundDelayBuffer != nil
            && surroundDelayCapacity > 0
        let hasReverb = config.reverbMix > 0 && reverbBuffers != nil
        let surroundLength = hasSurround
            ? max(1, min(config.surroundDelaySamples, surroundDelayCapacity))
            : 0
        if hasSurround, surroundLength != activeSurroundDelayLength {
            activeSurroundDelayLength = surroundLength
            surroundDelayIndex = 0
        }

        var sumSquares: Float = 0

        for frame in 0..<frameCount {
            let offset = frame * stride
            var l = left[offset]
            var r = rightPointer[offset]

            if bandCount > 0 {
                l = applyEQ(l, bandCount: bandCount, channel: 0)
                if isStereo {
                    r = applyEQ(r, bandCount: bandCount, channel: 1)
                }
            }

            if hasSurround, let delayBuffer = surroundDelayBuffer {
                let index = surroundDelayIndex
                let delayedLeft = delayBuffer[index]
                let delayedRight = delayBuffer[surroundDelayCapacity + index]
                delayBuffer[index] = l
                delayBuffer[surroundDelayCapacity + index] = r
                surroundDelayIndex = index + 1 < surroundLength ? index + 1 : 0
                let mix = config.surroundMix
                l += delayedRight * mix
                r += delayedLeft * mix
            }

            if hasReverb {
                let wetLeft = processReverb(l, channel: 0)
                l += wetLeft * config.reverbMix
                if isStereo {
                    let wetRight = processReverb(r, channel: 1)
                    r += wetRight * config.reverbMix
                }
            }

            if isStereo {
                left[offset] = l
                rightPointer[offset] = r
                sumSquares += l * l + r * r
                if ownsVisualizerLock {
                    ringWrite((l + r) * 0.5)
                }
            } else {
                left[offset] = l
                sumSquares += l * l
                if ownsVisualizerLock {
                    ringWrite(l)
                }
            }
        }

        if ownsVisualizerLock {
            os_unfair_lock_unlock(visualizerLock)
        }

        applyOutputStage(
            left: left,
            right: right,
            stride: stride,
            frameCount: frameCount,
            channels: channels,
            sumSquares: sumSquares,
            config: config
        )
    }

    // MARK: Audio-thread helpers

    @inline(__always)
    private func applyEQ(_ input: Float, bandCount: Int, channel: Int) -> Float {
        guard let states = eqStates else { return input }
        var x = input
        let base = channel * AudioDSPConstants.maxBands
        for band in 0..<bandCount {
            let coefficients = audioBands[band]
            let stateIndex = base + band
            let y = coefficients.b0 * x + states[stateIndex].z1
            states[stateIndex].z1 = coefficients.b1 * x - coefficients.a1 * y + states[stateIndex].z2
            states[stateIndex].z2 = coefficients.b2 * x - coefficients.a2 * y
            x = y
        }
        return x
    }

    @inline(__always)
    private func processReverb(_ input: Float, channel: Int) -> Float {
        guard let buffers = reverbBuffers,
              let lengths = reverbLengths,
              let indices = reverbIndices,
              let damp = reverbDamp else {
            return 0
        }

        let combBase = channel * 4
        var accumulator: Float = 0
        for comb in 0..<4 {
            let bufferIndex = combBase + comb
            let length = lengths[bufferIndex]
            let index = indices[bufferIndex]
            let buffer = buffers[bufferIndex]
            let output = buffer[index]
            let damped = output * (1 - AudioDSPConstants.reverbDamping)
                + damp[bufferIndex] * AudioDSPConstants.reverbDamping
            damp[bufferIndex] = damped
            buffer[index] = input + damped * AudioDSPConstants.reverbCombFeedback
            indices[bufferIndex] = index + 1 < length ? index + 1 : 0
            accumulator += output
        }
        accumulator *= 0.25

        let allpassBase = AudioDSPConstants.reverbCombCount + channel * 2
        for allpass in 0..<2 {
            let bufferIndex = allpassBase + allpass
            let length = lengths[bufferIndex]
            let index = indices[bufferIndex]
            let buffer = buffers[bufferIndex]
            let delayed = buffer[index]
            buffer[index] = accumulator + delayed * AudioDSPConstants.reverbAllpassFeedback
            accumulator = delayed - accumulator * AudioDSPConstants.reverbAllpassFeedback
            indices[bufferIndex] = index + 1 < length ? index + 1 : 0
        }
        return accumulator
    }

    private func applyOutputStage(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>?,
        stride: Int,
        frameCount: Int,
        channels: Int,
        sumSquares: Float,
        config: AudioDSPConfiguration
    ) {
        let trim = config.outputTrim * config.preampGain
        var gainStart = trim
        var gainEnd = trim
        if config.normalizationEnabled {
            let meanSquare = sumSquares / Float(max(frameCount * channels, 1))
            let rms = sqrtf(meanSquare)
            let minimumGain: Float = 0.3
            let maximumGain: Float = 3.0
            let targetRMS: Float = 0.14
            let oldGain = currentNormalizationGain
            var targetGain = oldGain
            if rms > 0.0004 {
                // Fast attack (turn loud material down), slow release.
                targetGain = min(max(targetRMS / rms, minimumGain), maximumGain)
            }
            let bufferDuration = Float(frameCount) / Float(sampleRate)
            let timeConstant: Float = targetGain < oldGain ? 0.08 : 0.8
            let smoothing = expf(-bufferDuration / timeConstant)
            var newGain = targetGain + (oldGain - targetGain) * smoothing
            newGain = min(max(newGain, minimumGain), maximumGain)
            gainStart = oldGain * trim
            gainEnd = newGain * trim
            currentNormalizationGain = newGain
        } else {
            currentNormalizationGain = 1
        }

        let step = (gainEnd - gainStart) / Float(frameCount)
        var gain = gainStart
        let isStereo = right != nil
        let rightPointer = right ?? left
        for frame in 0..<frameCount {
            let offset = frame * stride
            left[offset] = softLimit(left[offset] * gain)
            if isStereo {
                rightPointer[offset] = softLimit(rightPointer[offset] * gain)
            }
            gain += step
        }
    }

    @inline(__always)
    private func softLimit(_ value: Float) -> Float {
        let threshold = AudioDSPConstants.outputLimiterThreshold
        let magnitude = value < 0 ? -value : value
        if magnitude <= threshold { return value }
        let span = AudioDSPConstants.outputLimiterCeiling - threshold
        let compressed = threshold + span * tanhf((magnitude - threshold) / span)
        return value < 0 ? -compressed : compressed
    }

    @inline(__always)
    private func ringWrite(_ sample: Float) {
        guard let ring = visualizerRing else { return }
        ring[visualizerWriteIndex] = sample
        var next = visualizerWriteIndex + 1
        if next >= visualizerCapacity { next = 0 }
        visualizerWriteIndex = next
    }

    private func writeVisualizer(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>?,
        stride: Int,
        frames: Int
    ) {
        let rightPointer = right ?? left
        for frame in 0..<frames {
            let offset = frame * stride
            ringWrite((left[offset] + rightPointer[offset]) * 0.5)
        }
    }
}

// MARK: - C tap callbacks

private func roymAudioTapInit(
    _ tap: MTAudioProcessingTap,
    _ clientInfo: UnsafeMutableRawPointer?,
    _ tapStorageOut: UnsafeMutablePointer<UnsafeMutableRawPointer?>
) {
    tapStorageOut.pointee = clientInfo
}

private func roymAudioTapFinalize(_ tap: MTAudioProcessingTap) {
    let storage = MTAudioProcessingTapGetStorage(tap)
    Unmanaged<AudioDSPContext>.fromOpaque(storage).release()
}

private func roymAudioTapPrepare(
    _ tap: MTAudioProcessingTap,
    _ maxFrames: CMItemCount,
    _ processingFormat: UnsafePointer<AudioStreamBasicDescription>
) {
    let context = Unmanaged<AudioDSPContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    context.prepare(format: processingFormat.pointee)
}

private func roymAudioTapUnprepare(_ tap: MTAudioProcessingTap) {
    let context = Unmanaged<AudioDSPContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    context.unprepare()
}

private func roymAudioTapProcess(
    _ tap: MTAudioProcessingTap,
    _ numberFrames: CMItemCount,
    _ flags: MTAudioProcessingTapFlags,
    _ bufferListInOut: UnsafeMutablePointer<AudioBufferList>,
    _ numberFramesOut: UnsafeMutablePointer<CMItemCount>,
    _ flagsOut: UnsafeMutablePointer<MTAudioProcessingTapFlags>
) {
    let context = Unmanaged<AudioDSPContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    let status = MTAudioProcessingTapGetSourceAudio(
        tap,
        numberFrames,
        bufferListInOut,
        flagsOut,
        nil,
        numberFramesOut
    )
    guard status == noErr else { return }
    let frameCount = Int(numberFramesOut.pointee)
    guard frameCount > 0 else { return }
    context.process(bufferList: bufferListInOut, frameCount: frameCount)
}

enum AudioTapFactory {
    /// Creates a post-effects processing tap that owns a retained reference to
    /// `context` until the tap is finalized.
    static func makeProcessingTap(context: AudioDSPContext) -> MTAudioProcessingTap? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passRetained(context).toOpaque(),
            init: roymAudioTapInit,
            finalize: roymAudioTapFinalize,
            prepare: roymAudioTapPrepare,
            unprepare: roymAudioTapUnprepare,
            process: roymAudioTapProcess
        )
        // Xcode 26 / iOS 26 SDK changed how the CF audio-tap output is
        // imported (MTAudioProcessingTap? instead of Unmanaged<...>?). Keep
        // both the current and older Xcode 15/16 SDKs compiling.
        #if compiler(>=6.2)
        var tap: MTAudioProcessingTap?
        #else
        var tap: Unmanaged<MTAudioProcessingTap>?
        #endif
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault,
            &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects,
            &tap
        )
        if status != noErr {
            // Finalize will never be called, so balance the retain ourselves.
            if let clientInfo = callbacks.clientInfo {
                Unmanaged<AudioDSPContext>.fromOpaque(clientInfo).release()
            }
            return nil
        }
        #if compiler(>=6.2)
        return tap
        #else
        return tap?.takeRetainedValue()
        #endif
    }
}
