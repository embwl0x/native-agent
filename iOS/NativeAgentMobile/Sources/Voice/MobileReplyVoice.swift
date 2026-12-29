import AVFoundation
import NativeAgentShared
// Blueprint: | `MobileReplyVoice.swift` | The Mac's chosen Apple voice at the best quality this device has of it, or why it cannot be used; never another one |

enum MobileReplyVoice {
    @MainActor static func chosen() throws -> AVSpeechSynthesisVoice {
        guard let preference = iCloudSyncEngine.shared.voicePreference else {
            throw SpeechListener.Failure(
                "The Mac's voice preference has not synced. Open NativeAgent on the Mac and sync this \(PhoneDevice.name) to hear replies.")
        }
        guard let name = preference.nativeName, let language = preference.nativeLanguage else {
            throw SpeechListener.Failure(
                "The Mac's voice preference does not name an available Apple voice. Choose an installed voice on the Mac and sync again.")
        }
        let wanted = person(name)
        let same = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == language && person($0.name) == wanted }
        guard let voice = same.max(by: { $0.quality.rawValue < $1.quality.rawValue }) else {
            throw SpeechListener.Failure("""
                The Mac's voice “\(wanted)” is not installed on this \(PhoneDevice.name). Download that voice in \(PhoneDevice.name) Settings → \
                Accessibility → Read & Speak → Voices.
                """)
        }
        return voice
    }

    private static func person(_ name: String) -> String { name.components(separatedBy: " (")[0] }
}
