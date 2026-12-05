import AVFoundation
import Foundation
// Blueprint: | `VoicePreference.swift` | Stored quiet, native voice and cloud voice preferences |

/// Enforce quiet at the shared playback door so every route stays silent; file-only synthesis never opens an output device. An empty name selects the system or
/// cloud default.
public enum VoicePreference {
    public static let quietKey = "nativeagent.voice.quiet"
    public static let nameKey = "nativeagent.voice.name"

    public static let cloudDefaultName = "alloy"

    public static func quiet(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: quietKey)
    }

    public static func name(in defaults: UserDefaults = .standard) -> String {
        (defaults.string(forKey: nameKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Resolve the captured selection once for playback or the phone snapshot. Only an explicitly empty selection asks Apple for the system default.
    public static func nativeVoice(identifier: String) -> AVSpeechSynthesisVoice? {
        if identifier.isEmpty { return AVSpeechSynthesisVoice(language: nil) }
        return AVSpeechSynthesisVoice(identifier: identifier)
    }

    public static func cloudVoice(in defaults: UserDefaults = .standard) -> String {
        let chosen = name(in: defaults)
        return chosen.isEmpty ? cloudDefaultName : chosen
    }
}
