import BodyRuntime
import MacNerves
import NativeAgentShared
import ProviderRouting
import AppKit
// Blueprint: | `VoiceInputCapture+Chat.swift` | Mac chat voice capture: consent, and the voice that yields to it |

extension VoiceInputCapture {
    @MainActor
    static func forChat() -> VoiceInputCapture {
        VoiceInputCapture(
            requestSpeechAuthorization: {
                NSApp.activate()
                return await SystemPermissionPreflight.awaitSpeechAuthorization()
            },
            failureMessage: { UserFacingError.message($0, action: $1) },
            speech: { VoiceOutputController.sharedMessagePlayback.microphone($0) },
            onInstalling: { language in
                Task { @MainActor in
                    SystemToastCenter.shared.push(info: "Downloading on-device speech recognition for \(language). I keep up to two minutes of what you say until it is ready.",
                                                  autoDismissAfter: 8)
                }
            }
        )
    }
}
