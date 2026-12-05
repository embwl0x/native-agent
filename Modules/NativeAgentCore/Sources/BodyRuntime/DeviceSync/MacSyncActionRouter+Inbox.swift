import Foundation
import MindCore
import MacNerves
import SenseCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import ProviderRouting
// Blueprint: | `MacSyncActionRouter+Inbox.swift` | Signed Inbox and approval responses with canonical mutation and readback. |

extension MacSyncActionRouter {
    func phoneApprovalResponse(id: String, decision: String, device: String, inboxItem: String? = nil) async throws -> [String: String] {
        let owner = try sync.owner
        let row = try await owner.decidePhoneApproval(id: id, decision: decision, device: device)
        let accepted = row.decision != nil
        var response: [String: String] = ["status": "ok", "ok": "true", "id": row.id, "approvalId": row.id,
            "action": row.action, "title": row.title, "risk": row.risk, "createdAt": row.createdAt,
            "decisionAccepted": accepted ? "true" : "false", "decisionStatus": row.status]
        response["decision"] = row.decision
        response["resolvedAt"] = row.resolvedAt
        response["message"] = row.decisionWords
        if row.decision == "approved" {
            let verdict = row.executionResultClass
            response["result_class"] = verdict.rawValue
            response["status"] = verdict.receipt.status
            response["ok"] = verdict.receipt.ok.map { String($0) }
            response["executionStatus"] = verdict.receipt.status
            if row.executedAction == nil, ["agent.acp.permission", "agent.acp.connect"].contains(row.action),
               row.payload.objectValue?["kind"] == .string("agent_acp_live_approval") {
                response["status"] = "pending_approval"
            }
        }
        // A failed readback cannot undo the completed decision or be serialized as an absent row.
        let projection = await owner.workOverview()
        do {
            let canonical = try projection.approvals.get().first { $0.id == id }
            response["approvalJSON"] = String(decoding: try JSONEncoder().encode(canonical), as: UTF8.self)
            response["approvalReadbackRevision"] = String(Date().timeIntervalSince1970)
        } catch { response["approvalReadbackError"] = error.localizedDescription }
        if let inboxItem {
            do {
                let canonical = try projection.inbox.get().first { $0.id == inboxItem }
                response["inboxItemId"] = inboxItem
                response["inboxItemJSON"] = String(decoding: try JSONEncoder().encode(canonical), as: UTF8.self)
                response["inboxReadbackRevision"] = String(Date().timeIntervalSince1970)
            } catch { response["inboxReadbackError"] = error.localizedDescription }
        }
        return response
    }

    func phoneInboxResponse(_ action: InboxAction) async throws -> [String: String] {
        guard let id = action.payload["itemId"], !id.isEmpty,
              let raw = action.payload["actionId"], let answer = InboxActionVocabulary.routedAction(raw, itemID: id) else {
            throw PartCallError(code: "invalid_action", message: "inboxAction requires an itemId and one of its shown actionId values.")
        }
        if !id.hasPrefix("interaction:"), InboxActionVocabulary.isApprovalDecision(answer) {
            return try await phoneApprovalResponse(id: id, decision: answer, device: action.clientId, inboxItem: id)
        }
        let owner = try sync.owner
        var response = ["status": "ok", "ok": "true", "itemId": id, "actionId": raw]
        if id.hasPrefix("interaction:"), answer == "act" {
            response.merge(try await owner.answerPhoneInteraction(["action": "open", "itemID": id], device: action.clientId)) { _, new in new }
        } else {
            response["message"] = try await owner.faceAction(page: "inbox", row: id, action: answer, value: nil, device: action.clientId)
        }
        do {
            let projection = await owner.workOverview()
            let canonical = try projection.inbox.get().first { $0.id == id }
            response["inboxItemId"] = id
            response["inboxItemJSON"] = String(decoding: try JSONEncoder().encode(canonical), as: UTF8.self)
            response["inboxReadbackRevision"] = String(Date().timeIntervalSince1970)
        } catch { response["inboxReadbackError"] = error.localizedDescription }
        return response
    }
}
