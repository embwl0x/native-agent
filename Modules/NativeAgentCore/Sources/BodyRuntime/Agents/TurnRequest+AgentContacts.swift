import MindCore
import NativeAgentCore
// Blueprint: | `TurnRequest+AgentContacts.swift` | Run an admitted contact turn through chat with the held turn identity. |

extension TurnRequest {
    /// Contact admission already made this turn; run it without minting another identity.
    package func chat(on client: SwiftNativeChatOrchestrationClient, holding turn: Turn,
                      progress: TurnEventSink? = nil) async throws -> ChatResponse {
        try await client.chat(message: message, sessionId: sessionID, model: model,
            reasoningEffort: reasoningEffort, fileAccess: fileAccess, attachments: attachments,
            persona: persona, surface: surface, suppressUserAppend: suppressUserAppend,
            progress: progress, turn: turn, serviceTier: serviceTier ?? nil)
    }
}
