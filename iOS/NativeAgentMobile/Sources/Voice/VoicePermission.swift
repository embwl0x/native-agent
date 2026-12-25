import AVFoundation
import Foundation
import NativeAgentShared
import Speech
// Blueprint: | `VoicePermission.swift` | The microphone and on-device speech permission a press needs: known at once when given, asked once after a line of what it is for when not, and the reason when refused |

enum VoicePermission {
    static var isGiven: Bool {
        AVAudioApplication.shared.recordPermission == .granted && SFSpeechRecognizer.authorizationStatus() == .authorized
    }

    static func ask() async -> String? {
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined || AVAudioApplication.shared.recordPermission == .undetermined {
            await PhoneAsk.voice.say()
        }
        let speech = await requestSpeech()
        guard speech == .authorized else { return speechRefusal(speech) }
        guard await AVAudioApplication.requestRecordPermission() else { return "I need microphone access. Enable it in Settings." }
        return nil
    }

    private static func speechRefusal(_ status: SFSpeechRecognizerAuthorizationStatus) -> String {
        switch status {
        case .restricted: "Speech recognition is restricted on this device. Check Screen Time restrictions and Settings."
        case .denied: "I need speech recognition access. Enable it in Settings."
        default: "Speech recognition permission could not be confirmed. Open Settings and try again."
        }
    }

    private nonisolated static func requestSpeech() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { answer in
            SFSpeechRecognizer.requestAuthorization { answer.resume(returning: $0) }
        }
    }
}
