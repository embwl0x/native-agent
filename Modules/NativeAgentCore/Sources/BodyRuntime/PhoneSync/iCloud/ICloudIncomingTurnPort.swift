import Foundation
import NativeAgentShared
import NativeAgentCore
// Blueprint: | `ICloudIncomingTurnPort.swift` | Incoming phone turn engine port: resident chat, helper execution, presentation and control handoff |

@MainActor
public protocol ICloudIncomingTurnPort: Sendable {
    func residentChatClient() -> TurnRunner
    func helperReply(message: String, sessionID: String, attachments: [NativeAgentShared.MultimodalAttachment], fileAccess: String,
                     progress: TurnEventSink?, turn: Turn) async throws -> ChatResponse
    func handed(_ words: String, in sessionID: String) async -> InHand?
    func pointed(_ held: InHand, in sessionID: String) async -> InHand?
    func completed(sessionID: String?)
    func stopChatForControlHandoff(sessionID: String, messageDate: Date) async throws -> String
    func controlHandoffGeneration(sessionID: String) -> Int
    func holdsMessageAfterControlHandoff(sessionID: String, receivedAtGeneration: Int, sentAt: Date) -> Bool
    func awaitPendingChatStop(sessionID: String) async
}
