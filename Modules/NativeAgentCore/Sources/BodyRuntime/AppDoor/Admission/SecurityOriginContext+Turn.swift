import Foundation
import NativeAgentCore
import DeskCore
// Blueprint: | `SecurityOriginContext+Turn.swift` | `SecurityOriginContext.currentTurn`: ingress-bound origin proof |

extension SecurityOriginContext {
    public static func currentTurn(turn: Turn?,
        surface: String, source: String = "chat_runtime"
    ) -> SecurityOriginContext {
        let sessionId = turn?.verifiedSessionID?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let usableSessionId = sessionId?.isEmpty == false ? sessionId : nil
        let envelope = TurnEnvelope.current(turn: turn, surface: surface)
        let remote = ConversationSurfaceProfile(envelope.surface).isRemote
            || envelope.declaredRemote == true
        return SecurityOriginContext(
            surface: envelope.surface,
            sessionId: usableSessionId,
            userId: envelope.verifiedUserId,
            chatId: envelope.verifiedChatId,
            deviceId: nil,
            source: source,
            isRemote: remote,
            commandSignatureVerified: envelope.commandSignatureVerified,
            replay: envelope.approvedReplay
        )
    }
}
