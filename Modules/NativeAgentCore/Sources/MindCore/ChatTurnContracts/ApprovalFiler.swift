import NativeAgentCore
import PersistenceCore
import MacNerves
// Blueprint: | `ApprovalFiler.swift` | Durable approval filing and resolution port bound to the turn |

public protocol ApprovalFiler: Sendable {
    var pendingCards: (any NonBlockingApprovalFiler)? { get }

    func fileApprovalRequest(
        toolName: String,
        surface: String,
        payload: JSONValue,
        reason: String,
        turn: Turn
    ) async throws -> String

    func awaitResolution(id: String) async throws -> ApprovalDecision
}
