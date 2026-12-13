import Foundation
import NativeAgentCore
import NativeAgentShared
import MacNerves
// Blueprint: | `MacChatTurnPresentationPort.swift` | `MacChatTurnPresentationPort` protocol; `chatHasConversationRows`, `captureMacWorkContinuation` |

public enum MacChatTurnPresentationEvent: Sendable {
    case status(String)
}

@MainActor
public protocol MacChatTurnPresentationPort: AnyObject, Sendable {
    var macChatTurns: MacChatTurnRuntime { get }
    var macChatClient: TurnRunner { get }
    var activeChatSessionId: String { get }
    var knownChatSessionIDs: Set<String> { get }
    func chatHasConversationRows(sessionId: String) throws -> Bool
    func captureMacWorkContinuation(_ text: String, taskReference: String) async -> MacWorkContinuation?
    func animateMacChatMutation(_ mutation: () -> Void)
    func presentMacChatTurn(_ event: MacChatTurnPresentationEvent)
    func recordMacControlHandoff(text: String, reply: String, sessionId: String, turn: Turn) async throws
    func cancelICloudChatTurnForControlHandoff(sessionId: String)
    func showMacChatUserBubble(_ text: String, attachments: [NativeAgentShared.MultimodalAttachment], sessionId: String, turn: Turn)
    func runMacChatTurnBody(
        _ text: String, attachments: [NativeAgentShared.MultimodalAttachment],
        sessionId: String, generation: Int,
        hideUserBubble: Bool, activityIdentity: MacChatTurnIdentity, turn: Turn
    ) async
}
