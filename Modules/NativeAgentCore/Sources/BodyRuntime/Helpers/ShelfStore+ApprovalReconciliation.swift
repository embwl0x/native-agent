import Foundation
import MacNerves
// Blueprint: | `ShelfStore+ApprovalReconciliation.swift` | `ShelfStore`: all readers project canonical approval decisions after shelf evidence |

extension ShelfStore {
    public nonisolated static func approvalStates(dataRoot: URL) throws -> [String: ApprovalRecord.State] {
        let rows = try ApprovalInbox(root: dataRoot).recordsUnlocked()
        return Dictionary(rows.map { ($0.id, $0.state) }, uniquingKeysWith: { first, _ in first })
    }

    public nonisolated static func reconciled(_ entry: ShelfEntry, approvals: [String: ApprovalRecord.State]) throws -> ShelfEntry {
        guard entry.runtimeStatus == .waitingForApproval else { return entry }
        guard let approvalID = entry.approvalID else {
            throw StandingBotsError.corruptStore("""
                Helper result \(entry.id) is waiting for an approval whose identity is missing. Restore its approval evidence before \
                settling the result.
                """)
        }
        guard let state = approvals[approvalID] else {
            throw StandingBotsError.corruptStore("""
                Approval \(approvalID) for helper result \(entry.id) is unavailable. Restore its decision evidence before settling the \
                result.
                """)
        }
        guard state.isTerminal else { return entry }
        var entry = entry
        entry.status = .interrupted
        entry.statusDetail = "That approval has been decided."
        return entry
    }

    func reconciling(_ entries: [ShelfEntry], persist: Bool = true) throws -> [ShelfEntry] {
        guard entries.contains(where: { $0.runtimeStatus == .waitingForApproval }) else { return entries }
        return try reconciling(entries, approvals: Self.approvalStates(dataRoot: dataRoot), persist: persist)
    }

    private func reconciling(_ entries: [ShelfEntry], approvals: [String: ApprovalRecord.State], persist: Bool) throws -> [ShelfEntry] {
        return try entries.map { stored in
            let entry = try Self.reconciled(stored, approvals: approvals)
            if persist, entry.runtimeStatus != stored.runtimeStatus { try settleApproval(stored.id, detail: entry.statusDetail ?? "") }
            return entry
        }
    }
}
