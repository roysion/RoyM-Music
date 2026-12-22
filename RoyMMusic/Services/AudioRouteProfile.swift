import Foundation
import AVFoundation

/// Maps the current `AVAudioSession` output route to an `AudioOutputProfileKey`.
/// Call from the main/control thread (for example inside the route-change
/// handler in `PlaybackController`).
enum AudioRouteProfile {
    /// Classifies a single output port. Bluetooth > wired > speaker > other.
    static func profileKey(for portType: AVAudioSession.Port) -> AudioOutputProfileKey {
        switch portType {
        case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE:
            return .bluetooth
        case .headphones, .headsetMic, .lineOut, .usbAudio:
            return .wiredHeadphones
        case .builtInSpeaker, .builtInReceiver:
            return .speaker
        default:
            return .other
        }
    }

    /// Maps a full output route to a profile bucket. A route can report more
    /// than one output port (for example AirPlay plus a local speaker); the
    /// most specific bucket wins.
    static func profileKey(for route: AVAudioSessionRouteDescription) -> AudioOutputProfileKey {
        let keys = route.outputs.map { profileKey(for: $0.portType) }
        if keys.contains(.bluetooth) { return .bluetooth }
        if keys.contains(.wiredHeadphones) { return .wiredHeadphones }
        if keys.contains(.speaker) { return .speaker }
        if let first = keys.first { return first }
        return .other
    }

    /// Resolves the profile key for the audio session's current route.
    static func currentProfileKey(
        session: AVAudioSession = AVAudioSession.sharedInstance()
    ) -> AudioOutputProfileKey {
        profileKey(for: session.currentRoute)
    }

    /// Non-mutating lookup: the saved profile for the current route, or the
    /// settings' live workbench values when the route has no saved profile.
    static func activeWorkbenchValues(
        in settings: AppSettings,
        session: AVAudioSession = AVAudioSession.sharedInstance()
    ) -> AudioWorkbenchValues {
        let key = currentProfileKey(session: session)
        return settings.audioWorkbenchProfile(for: key) ?? settings.audioWorkbenchValues.normalized
    }
}


extension AppSettings {
    /// Route-change entry point: maps the current AVAudioSession route to a
    /// profile key and activates that profile. Safe to call on every route
    /// change notification; it is a no-op when the route maps to the profile
    /// already active.
    mutating func applyCurrentAudioRouteProfile() {
        activateAudioWorkbenchProfile(AudioRouteProfile.currentProfileKey())
    }
}
