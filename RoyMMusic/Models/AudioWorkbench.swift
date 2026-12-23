import Foundation

// MARK: - Workbench values

/// Values for the custom audio workbench. Every field is sanitized by `init`
/// and `normalized`, so the DSP engine and the UI can never observe an
/// out-of-range or malformed value (for example from an older settings file).
///
/// The five EQ bands match `AudioDSPConstants.bandFrequencies` and are always
/// stored in this order: 80 Hz, 250 Hz, 1 kHz, 3 kHz, 8 kHz.
struct AudioWorkbenchValues: Codable, Equatable, Sendable {
    static let bandCount = 5
    /// Must stay in sync with `AudioDSPConstants.bandFrequencies`.
    static let frequencies: [Float] = [80, 250, 1_000, 3_000, 8_000]
    static let bandTitles = ["80", "250", "1k", "3k", "8k"]
    static let bandAccessibilityTitles = [
        String(localized: "80 赫兹"),
        String(localized: "250 赫兹"),
        String(localized: "1 千赫兹"),
        String(localized: "3 千赫兹"),
        String(localized: "8 千赫兹")
    ]

    static let gainRange: ClosedRange<Double> = -12...12
    static let preampRange: ClosedRange<Double> = -12...12
    static let reverbRange: ClosedRange<Double> = 0...0.5
    static let surroundRange: ClosedRange<Double> = 0...0.65

    var gains: [Double]
    /// Applied as a linear gain of `10^(preamp/20)` by the engine.
    var preamp: Double
    var reverbMix: Double
    var surroundMix: Double

    /// A flat/neutral workbench: no EQ, no preamp, no reverb, no surround.
    static let flat = AudioWorkbenchValues()

    init(
        gains: [Double] = [0, 0, 0, 0, 0],
        preamp: Double = 0,
        reverbMix: Double = 0,
        surroundMix: Double = 0
    ) {
        var padded = Array(gains.prefix(Self.bandCount))
        while padded.count < Self.bandCount {
            padded.append(0)
        }
        self.gains = padded.map { Self.sanitize($0, in: Self.gainRange) }
        self.preamp = Self.sanitize(preamp, in: Self.preampRange)
        self.reverbMix = Self.sanitize(reverbMix, in: Self.reverbRange)
        self.surroundMix = Self.sanitize(surroundMix, in: Self.surroundRange)
    }

    /// Returns a copy with exactly five bands and every value clamped to the
    /// documented limits. Non-finite input becomes the neutral value.
    var normalized: AudioWorkbenchValues {
        AudioWorkbenchValues(
            gains: gains,
            preamp: preamp,
            reverbMix: reverbMix,
            surroundMix: surroundMix
        )
    }

    /// Whether any band or effect amount differs from the flat workbench.
    var isFlat: Bool {
        self == .flat
    }

    mutating func setGain(_ gain: Double, at index: Int) {
        guard gains.indices.contains(index) else { return }
        gains[index] = Self.sanitize(gain, in: Self.gainRange)
    }

    private static func sanitize(_ value: Double, in range: ClosedRange<Double>) -> Double {
        guard value.isFinite else { return range.contains(0) ? 0 : range.lowerBound }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    private enum CodingKeys: String, CodingKey {
        case gains
        case preamp
        case reverbMix
        case surroundMix
    }

    /// Tolerant decoding: older or hand-edited settings may omit fields or
    /// carry a differently sized band array. Missing values fall back to flat.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedGains = (try? container.decode([Double].self, forKey: .gains)) ?? []
        let decodedPreamp = (try? container.decode(Double.self, forKey: .preamp)) ?? 0
        let decodedReverb = (try? container.decode(Double.self, forKey: .reverbMix)) ?? 0
        let decodedSurround = (try? container.decode(Double.self, forKey: .surroundMix)) ?? 0
        self.init(
            gains: decodedGains,
            preamp: decodedPreamp,
            reverbMix: decodedReverb,
            surroundMix: decodedSurround
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(gains, forKey: .gains)
        try container.encode(preamp, forKey: .preamp)
        try container.encode(reverbMix, forKey: .reverbMix)
        try container.encode(surroundMix, forKey: .surroundMix)
    }
}

// MARK: - Custom presets

/// A user-named snapshot of the workbench values. Persisted in `AppSettings`
/// and applied from the settings workbench. Not tied to a specific output
/// device: applying it updates the active device profile's live values.
struct AudioCustomPreset: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var name: String
    var values: AudioWorkbenchValues
    var createdAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        values: AudioWorkbenchValues,
        createdAt: Date = Date()
    ) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = id
        self.name = String((trimmed.isEmpty ? String(localized: "未命名预设") : trimmed).prefix(24))
        self.values = values.normalized
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case values
        case createdAt
    }

    /// Tolerant decoding keeps saved presets usable even if an entry is
    /// partially corrupt; it never fails the whole settings decode.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = (try? container.decode(UUID.self, forKey: .id)) ?? UUID()
        let rawName = (try? container.decode(String.self, forKey: .name)) ?? ""
        let values = (try? container.decode(AudioWorkbenchValues.self, forKey: .values)) ?? .flat
        let createdAt = (try? container.decode(Date.self, forKey: .createdAt))
            ?? Date(timeIntervalSince1970: 0)
        self.init(id: id, name: rawName, values: values, createdAt: createdAt)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(values, forKey: .values)
        try container.encode(createdAt, forKey: .createdAt)
    }
}

// MARK: - Output device profiles

/// Coarse device buckets used for per-output workbench profiles.
enum AudioOutputProfileKey: String, Codable, CaseIterable, Identifiable, Sendable {
    case speaker
    case wiredHeadphones
    case bluetooth
    case other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .speaker: return String(localized: "扬声器")
        case .wiredHeadphones: return String(localized: "有线耳机")
        case .bluetooth: return String(localized: "蓝牙")
        case .other: return String(localized: "其他")
        }
    }

    var iconName: String {
        switch self {
        case .speaker: return "hifispeaker.fill"
        case .wiredHeadphones: return "headphones"
        case .bluetooth: return "dot.radiowaves.left.and.right"
        case .other: return "speaker.wave.2.fill"
        }
    }
}

// MARK: - Settings helpers

extension AppSettings {
    // MARK: Live workbench values

    /// Resets the live workbench values to flat without changing mode or
    /// saved presets/profiles.
    mutating func resetAudioWorkbenchValues() {
        audioWorkbenchValues = .flat
    }

    // MARK: Per-output-device profiles

    /// Saved profile for `key`, if one has been stored.
    func audioWorkbenchProfile(for key: AudioOutputProfileKey) -> AudioWorkbenchValues? {
        audioWorkbenchProfiles[key.rawValue]?.normalized
    }

    /// Saves the live workbench values into `key`'s slot (the active slot by
    /// default). Does not switch the active slot.
    mutating func saveAudioWorkbenchProfile(for key: AudioOutputProfileKey? = nil) {
        let target = key ?? audioWorkbenchActiveProfile
        audioWorkbenchValues = audioWorkbenchValues.normalized
        audioWorkbenchProfiles[target.rawValue] = audioWorkbenchValues
    }

    /// Switches the active output profile. The live values are first saved to
    /// the previously active slot so unsaved edits are not lost; the target
    /// slot's saved values are loaded when present. If the target has never
    /// been saved, the current live values are kept as its starting point.
    mutating func activateAudioWorkbenchProfile(_ key: AudioOutputProfileKey) {
        guard key != audioWorkbenchActiveProfile else {
            audioWorkbenchValues = audioWorkbenchValues.normalized
            return
        }
        audioWorkbenchValues = audioWorkbenchValues.normalized
        audioWorkbenchProfiles[audioWorkbenchActiveProfile.rawValue] = audioWorkbenchValues
        audioWorkbenchActiveProfile = key
        if let saved = audioWorkbenchProfiles[key.rawValue] {
            audioWorkbenchValues = saved.normalized
        }
    }

    /// Removes a saved profile slot. The live values are left untouched.
    mutating func deleteAudioWorkbenchProfile(for key: AudioOutputProfileKey) {
        audioWorkbenchProfiles.removeValue(forKey: key.rawValue)
    }

    // MARK: Custom presets

    /// Saves the live workbench values under a user-visible name. A name that
    /// already exists (case-insensitive) is replaced in place; otherwise a new
    /// preset is appended. Returns the resulting preset.
    @discardableResult
    mutating func saveAudioWorkbenchPreset(named rawName: String) -> AudioCustomPreset {
        let values = audioWorkbenchValues.normalized
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = String((trimmed.isEmpty ? String(localized: "未命名预设") : trimmed).prefix(24))
        if let index = audioEffectCustomPresets.firstIndex(where: {
            $0.name.caseInsensitiveCompare(name) == .orderedSame
        }) {
            var preset = audioEffectCustomPresets[index]
            preset.values = values
            preset.createdAt = Date()
            audioEffectCustomPresets[index] = preset
            return preset
        }
        let preset = AudioCustomPreset(name: name, values: values)
        audioEffectCustomPresets.append(preset)
        return preset
    }

    /// Applies a saved preset: replaces the live workbench values, switches to
    /// custom mode and clears the A/B bypass so the result is immediately
    /// audible.
    mutating func applyAudioWorkbenchPreset(id: UUID) {
        guard let preset = audioEffectCustomPresets.first(where: { $0.id == id }) else { return }
        audioWorkbenchValues = preset.values.normalized
        audioEffect = .custom
        audioWorkbenchBypassed = false
    }

    mutating func deleteAudioWorkbenchPreset(id: UUID) {
        audioEffectCustomPresets.removeAll { $0.id == id }
    }
}
