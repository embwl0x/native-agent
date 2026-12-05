import MindCore
import MacNerves
import Foundation
import SenseCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AgentConversationApproval.swift` | Approved contact replay through the initiating exchange and ordinary gates. |

public enum AgentConversationApproval {
    /// Approval replay and repair dry runs must traverse the original gated dispatch chain.
    package static func replay(turn: Turn, mac: MacOperationContext, conversation: AgentConversationContext, workspace: WorkspaceOperation,
                              id: String, dataRoot: URL, awaitingHostReply: Bool = false,
                              dispatch: @escaping AgentConversationSession.Dispatch,
                              perform: @escaping @Sendable (Turn, AgentConversationContext,
                                  MacOperationContext) async throws -> JSONValue) async throws -> JSONValue {
        if awaitingHostReply {
            return try await perform(turn, conversation.internalRead, mac)
        }
        return try await AgentConversationSession.replayApproval(turn: turn, mac: mac, conversation: conversation, workspace: workspace, id,
            dataRoot: dataRoot, dispatch: dispatch, perform: perform)
    }
}
