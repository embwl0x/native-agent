import AVFoundation
import Foundation
// Blueprint: | `VoicePreference.swift` | Stored quiet, native voice and cloud voice preferences |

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

    public static func nativeVoice(identifier: String) -> AVSpeechSynthesisVoice? {
        if identifier.isEmpty { return AVSpeechSynthesisVoice(language: nil) }
        return AVSpeechSynthesisVoice(identifier: identifier)
    }

    public static func cloudVoice(in defaults: UserDefaults = .standard) -> String {
        let chosen = name(in: defaults)
        return chosen.isEmpty ? cloudDefaultName : chosen
    }
}
