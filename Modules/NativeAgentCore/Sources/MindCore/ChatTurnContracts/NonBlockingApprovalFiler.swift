import Foundation
import PersistenceCore
import MacNerves
// Blueprint: | `NonBlockingApprovalFiler.swift` | Approval filing port for transports that keep receiving while a decision is pending |

/// Nonblocking transports return the durable request immediately so their loop can keep receiving the user's decision.
public protocol NonBlockingApprovalFiler: ApprovalFiler {
    func pendingApprovalResult(
        id: String,
        toolName: String,
        surface: String,
        reason: String
    ) async -> JSONValue
}

public extension NonBlockingApprovalFiler {
    var pendingCards: (any NonBlockingApprovalFiler)? { self }

    func awaitResolution(id: String) async throws -> ApprovalDecision {
        throw NSError(domain: "NativeAgentChatApprovalFiler", code: -1,
            userInfo: [NSLocalizedDescriptionKey:
                "This approval filer is nonblocking; resolved approvals execute through the canonical inbox."])
    }
}
