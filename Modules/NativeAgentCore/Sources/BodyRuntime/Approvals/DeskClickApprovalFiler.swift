import Foundation
import NativeAgentCore
import PersistenceCore
import MacNerves
import MindCore
// Blueprint: | `DeskClickApprovalFiler.swift` | Package-scoped local-click approval filing under `ApprovalTransactions` |

package struct DeskClickApprovalFiler: ApprovalFiler {
    package var pendingCards: (any NonBlockingApprovalFiler)? { nil }
    let dataRoot: URL

    package init(dataRoot: URL) { self.dataRoot = dataRoot }

    package func fileApprovalRequest(
        toolName: String, surface: String, payload: JSONValue, reason: String, turn: Turn
    ) async throws -> String {
        let inbox = ApprovalInbox(root: dataRoot)
        let body: JSONValue = .object([
            "action": .string(toolName),
            "payload": payload,
            "reason": .string(reason + " — auto-approved: initiated by a local desk click"),
            "remoteResolvable": .bool(false),
        ])
        let record = try await inbox.create(body, turn: turn)
        _ = try await inbox.resolve(
            record.id, decision: .approved, decidedBy: "local_desk_click")
        return record.id
    }

    package func awaitResolution(id: String) async throws -> ApprovalDecision {
        let record = try await ApprovalInbox(root: dataRoot).get(id)
        guard record.status == "resolved",
              let rawDecision = record.decision,
              let decision = ApprovalDecision(rawValue: rawDecision) else {
            throw ApprovalInboxError.malformedResponse("Desk approval has no persisted resolution")
        }
        return decision
    }
}
