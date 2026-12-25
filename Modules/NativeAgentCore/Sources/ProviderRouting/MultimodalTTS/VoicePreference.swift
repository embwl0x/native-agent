import AVFoundation
import Foundation
// Blueprint: | `VoicePreference.swift` | Stored quiet choice, and the Mac's own voice and the cloud voice as separate selections, parted once from the name they shared by the saved route and the voices installed |

public enum VoicePreference {
    public static let quietKey = "nativeagent.voice.quiet"
    public static let nameKey = "nativeagent.voice.name"
    public static let cloudNameKey = "nativeagent.voice.cloud_name"

    public static let cloudDefaultName = "alloy"

    public static func quiet(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: quietKey)
    }

    public static func nativeName(in defaults: UserDefaults = .standard) -> String? {
        if let saved = stored(nameKey, in: defaults) { return saved }
        return stored(cloudNameKey, in: defaults) == nil ? "" : nil
    }

    public static func cloudName(in defaults: UserDefaults = .standard) -> String {
        stored(cloudNameKey, in: defaults) ?? ""
    }

    public static func setNativeName(_ name: String, in defaults: UserDefaults = .standard) {
        if stored(cloudNameKey, in: defaults) == nil { defaults.set("", forKey: cloudNameKey) }
        defaults.set(name, forKey: nameKey)
    }

    public static func setCloudName(_ name: String, in defaults: UserDefaults = .standard) {
        if let native = nativeName(in: defaults) { defaults.set(native, forKey: nameKey) }
        defaults.set(name, forKey: cloudNameKey)
    }

    public static func hasSharedName(in defaults: UserDefaults = .standard) -> Bool {
        stored(cloudNameKey, in: defaults) == nil && stored(nameKey, in: defaults)?.isEmpty == false
    }

    public static func separateSharedName(readsWithCloud: Bool, in defaults: UserDefaults = .standard) {
        guard hasSharedName(in: defaults), let saved = stored(nameKey, in: defaults) else { return }
        if readsWithCloud, nativeVoice(identifier: saved) == nil {
            defaults.set(saved, forKey: cloudNameKey)
            defaults.removeObject(forKey: nameKey)
        } else {
            defaults.set("", forKey: cloudNameKey)
        }
    }

    public static func nativeVoice(identifier: String) -> AVSpeechSynthesisVoice? {
        if identifier.isEmpty { return AVSpeechSynthesisVoice(language: nil) }
        return AVSpeechSynthesisVoice(identifier: identifier)
    }

    public static func cloudVoice(in defaults: UserDefaults = .standard) -> String {
        let chosen = cloudName(in: defaults)
        return chosen.isEmpty ? cloudDefaultName : chosen
    }

    private static func stored(_ key: String, in defaults: UserDefaults) -> String? {
        defaults.string(forKey: key)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
