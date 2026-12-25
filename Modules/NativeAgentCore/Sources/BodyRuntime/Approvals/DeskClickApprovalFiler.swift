import Foundation
import NativeAgentCore
import PersistenceCore
import MacNerves
import MindCore
// Blueprint: | `DeskClickApprovalFiler.swift` | Check the saved decision returned by `ApprovalInbox` for a local Desk click |

package struct DeskClickApprovalFiler: ApprovalFiler {
    let dataRoot: URL

    package init(dataRoot: URL) { self.dataRoot = dataRoot }

    package func fileApprovalRequest(
        toolName: String, surface: String, payload: JSONValue, reason: String, turn: Turn
    ) async throws -> FiledApproval {
        let inbox = ApprovalInbox(root: dataRoot)
        let body: JSONValue = .object([
            "action": .string(toolName),
            "payload": payload,
            "reason": .string(reason + " — auto-approved: initiated by a local desk click"),
            "remoteResolvable": .bool(false),
        ])
        let record = try await inbox.create(body, turn: turn)
        let resolved = try await inbox.resolve(record.id, decision: .approved, decidedBy: "local_desk_click")
        guard resolved.id == record.id, resolved.status == "resolved",
              let decision = resolved.approvalDecision else {
            throw AutonomyGateError.notRun(.approvalResolutionFailed)
        }
        return .resolved(id: resolved.id, decision: decision)
    }
}
