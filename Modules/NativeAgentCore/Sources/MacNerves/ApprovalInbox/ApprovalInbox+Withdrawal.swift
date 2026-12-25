import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ApprovalInbox+Withdrawal.swift` | The agent takes back its own ask while it waits; another agent's ask stays the user's |

extension ApprovalInbox {
    public nonisolated static let agentWithdrew = "agent_withdraw"
    public nonisolated static let sendStopped = "send stopped"

    public func ownWaitingAsk(_ id: String) async throws -> ApprovalRecord {
        func refusal(_ code: String, _ words: String, personDecides: Bool = false) -> ToolFailureError {
            ToolFailureError(words, effects: .none, owner: "approval " + id, personDecides: personDecides, code: code, status: .refused)
        }
        let record: ApprovalRecord
        do { record = try await get(id) } catch {
            throw refusal("approval_unreadable", "Approval \(id) didn't read, so nothing was withdrawn. \(error.localizedDescription)")
        }
        guard !record.state.isTerminal else {
            throw refusal("not_pending", "That approval is \(record.status), not waiting, so there is nothing to withdraw.")
        }
        guard record.payload.objectValue?["peer_id"] == nil else {
            throw refusal("owners_call", "That approval is another agent's ask, not yours, so answering it is the user's. Leave it for them.",
                          personDecides: true)
        }
        return record
    }

    @discardableResult
    public func withdraw(_ id: String, by who: String = ApprovalInbox.agentWithdrew) async throws -> ApprovalRecord {
        _ = try await ownWaitingAsk(id)
        return try await resolve(id, decision: .canceled, provenance: .local(decidedBy: who))
    }
}
