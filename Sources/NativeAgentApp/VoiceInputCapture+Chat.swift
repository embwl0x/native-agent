import BodyRuntime
import MacNerves
import AppKit
// Blueprint: | `VoiceInputCapture+Chat.swift` | Mac chat voice capture and consent |

extension VoiceInputCapture {
    @MainActor
    static func forChat() -> VoiceInputCapture {
        VoiceInputCapture(
            recognitionContext: { [AgentVoice.live.name] },
            requestSpeechAuthorization: {
                NSApp.activate()
                return await SystemPermissionPreflight.awaitSpeechAuthorization()
            },
            failureMessage: { UserFacingError.message($0, action: $1) }
        )
    }
}
