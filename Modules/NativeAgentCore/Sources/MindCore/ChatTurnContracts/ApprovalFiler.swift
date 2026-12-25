import NativeAgentCore
import PersistenceCore
import MacNerves
// Blueprint: | `ApprovalFiler.swift` | Durable approval filing and resolution port bound to the turn |

public protocol ApprovalFiler: Sendable {
    func fileApprovalRequest(
        toolName: String,
        surface: String,
        payload: JSONValue,
        reason: String,
        turn: Turn
    ) async throws -> FiledApproval
}

public protocol NonBlockingApprovalFiler: ApprovalFiler {}

public enum FiledApproval: Sendable {
    case pending(id: String, location: String)
    case resolved(id: String, decision: ApprovalDecision)

    public var id: String {
        switch self {
        case .pending(let id, _), .resolved(let id, _): id
        }
    }
}
