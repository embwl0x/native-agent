import NativeAgentShared
import Foundation
import os
import CryptoKit
import NativeAgentCore
import PersistenceCore
import MacNerves
import MindCore
import SenseCore
// Blueprint: | `AgentConversationStore+Persistence.swift` | Atomic conversation saves, indexed queue and release transitions, changed sends and birth steering |

extension AgentConversationStore {
    func reconcileDeniedApprovals(_ rows: inout [AgentConversationRecord]) throws -> Bool {
        let held = rows.indices.filter {
            guard case .object(let receipt)? = rows[$0].receipt else { return false }
            return receipt["approvalId"] != nil && AgentConversationRecord.approvalWaits(receipt["status"]?.stringValue ?? "")
        }
        let ledgerHeld = rows.indices.filter { rows[$0].exchanges?.contains { $0.approvalId != nil && AgentConversationRecord.approvalWaits(
            $0.status) } == true }
        guard !held.isEmpty || !ledgerHeld.isEmpty else { return false }
        let decisions = try ApprovalInbox.loadApprovalRowsChecked(
            at: fileURL.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("workflows/approvals/requests.json"))
        var changed = false
        func decided(_ card: String) -> String? {
            guard let decision = decisions.first(where: { if case .object(let value) = $0 { value["id"] == .string(card) } else { false } }),
                  case .object(let approval) = decision, approval["status"] == .string("resolved"),
                  case .string(let status)? = approval["decision"], ["denied", "canceled"].contains(status) else { return nil }
            return status
        }
        for i in ledgerHeld {
            guard var history = rows[i].exchanges else { continue }
            for index in history.indices where history[index].approvalId != nil && AgentConversationRecord.approvalWaits(history[index].status)
                && history[index].id != rows[i].operationID {
                guard let status = decided(history[index].approvalId!) else { continue }
                history[index].status = status; history[index].phase = "ready"
                if history[index].settledAt == nil { history[index].settledAt = Date() }
                changed = true
            }
            rows[i].exchanges = try AgentConversationExchange.bounded(history, file: fileURL)
        }
        for i in held {
            guard case .object(let receipt)? = rows[i].receipt,
                  let decision = decisions.first(where: { if case .object(let value) = $0 { value["id"] == receipt["approvalId"] } else { false } }),
                  case .object(let approval) = decision, approval["status"] == .string("resolved"),
                  case .string(let status)? = approval["decision"], ["denied", "canceled"].contains(status) else { continue }
            let outcome: ToolNotRunStatus = status == "denied" ? .personDenied : .approvalCanceled
            rows[i].receipt = .object(["status": .string(status), "sent": .bool(false), "completed": .bool(false),
                "approvalId": receipt["approvalId"]!, "detail": .string(outcome.sentence())])
            rows[i].phase = "ready"; rows[i].automaticRead = false; rows[i].nextReadAt = nil; rows[i].deliveryState = nil
            try Self.absorbExchange(into: &rows[i], file: fileURL)
            changed = true
        }
        return changed
    }

    func select(_ rows: [AgentConversationRecord], scope: String, agent: String, label: String?) throws -> AgentConversationRecord? {
        let matches = rows.filter { $0.scopeSessionID == scope && $0.agent == agent }
        if let label {
            let named = matches.filter { $0.id == label || $0.label.caseInsensitiveCompare(label) == .orderedSame }
            guard Set(named.map { $0.conversationID ?? $0.id }).count <= 1 else {
                throw Failure(message: "Choose a conversation: more than one is named “\(label)”; name it by id: "
                    + named.map(\.id).joined(separator: ", "))
            }
            return named.max { $0.updatedAt < $1.updatedAt }
        }
        if let held = Self.ownThread(scope: scope, agent: agent) {
            return matches.filter { $0.conversationID == held }.max { $0.updatedAt < $1.updatedAt }
        }
        return matches.first(where: { $0.selected }) ?? matches.max { $0.updatedAt < $1.updatedAt }
    }

    func locked<T>(_ work: (inout [AgentConversationRecord], [AgentConversationRecord]) throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        return try CredentialFileLock.withLock(fileURL) {
            let committed = try loadCommitted()
            var rows = try normalizing(committed)
            return try work(&rows, committed)
        }
    }
    func load() throws -> [AgentConversationRecord] {
        try normalizing(loadCommitted())
    }

    private static let committedRecords = StampedMemo<URL, [AgentConversationRecord]>(capacity: 4)

    func loadCommitted() throws -> [AgentConversationRecord] {
        try Self.committedRecords.value(for: fileURL, stamps: { [SnapshotTailOpLog.fileStamp(fileURL)] }) {
            try readCommitted()
        }
    }

    private func readCommitted() throws -> [AgentConversationRecord] {
        let data: Data
        do { data = try Data(contentsOf: fileURL) }
        catch CocoaError.fileReadNoSuchFile { return [] }
        guard data.count <= 50 * 1024 * 1024 else { throw Failure(message: "Saved conversations are too large to read safely.") }
        let rows = try JSONDecoder().decode([AgentConversationRecord].self, from: data)
        guard rows.count <= 512, Set(rows.map(\.id)).count == rows.count,
              rows.allSatisfy({ UUID(uuidString: $0.id) != nil && UUID(uuidString: $0.operationID) != nil && !$0.scopeSessionID.isEmpty }) else {
            throw Failure(message: "Saved conversations are unavailable; existing records were preserved.")
        }
        for row in rows {
            guard row.operationStartedAt != nil else {
                throw Failure(message: """
                    Conversation \(row.id) has no operation start time. Repair its retained evidence in \(fileURL.path); existing bytes were \
                    preserved.
                    """)
            }
            try AgentConversationExchange.validate(row.exchanges, file: fileURL)
        }
        return rows
    }

    private func normalizing(_ committed: [AgentConversationRecord]) throws -> [AgentConversationRecord] {
        guard !committed.isEmpty else { return committed }
        var rows = committed
        let root = fileURL.deletingLastPathComponent().deletingLastPathComponent()
        let life = try DataRootLife.current(in: root)
        for i in rows.indices {
            for j in rows[i].queued?.indices ?? 0..<0 where DataRootLife.life(of: rows[i].queued?[j].lifeID) != life {
                rows[i].queued?[j].held = DataRootLife.stoppedReason
                rows[i].queued?[j].waitingForMac = nil
                if rows[i].queueReservation == rows[i].queued?[j].id { rows[i].queueReservation = nil }
            }
            for j in rows[i].exchanges?.indices ?? 0..<0 where Self.retainsHeldDelivery(rows[i].exchanges?[j].status ?? "")
                && DataRootLife.life(of: rows[i].exchanges?[j].lifeID) != life {
                rows[i].exchanges?[j].phase = "stopped"
                rows[i].exchanges?[j].status = DataRootLife.stoppedReason
            }
            guard DataRootLife.life(of: rows[i].lifeID) != life,
                  ["sending", "waiting"].contains(rows[i].phase) || rows[i].automaticRead || rows[i].deliveryState == "delivering" else { continue }
            rows[i].phase = "stopped"
            rows[i].stop = .init(outcome: .stopped, operationID: rows[i].operationID,
                                 at: rows[i].updatedAt, detail: DataRootLife.stoppedReason)
            rows[i].automaticRead = false
            rows[i].notice = nil
            rows[i].nextReadAt = nil
            rows[i].deliveryState = "stopped"
            var receipt: [String: JSONValue] = rows[i].receipt.flatMap { if case .object(let fields) = $0 { fields } else { nil } } ?? [:]
            receipt["status"] = .string("stopped")
            receipt["reason"] = .string(DataRootLife.stoppedReason)
            rows[i].receipt = .object(receipt)
        }
        return rows
    }
    func save(_ rows: [AgentConversationRecord], committed: [AgentConversationRecord],
              birth: (id: String, sources: [String])? = nil) throws {
        guard rows != committed else { return }
        let previous = try normalizing(committed)
        let byID = Dictionary(uniqueKeysWithValues: committed.indices.map { (committed[$0].id, $0) })
        var rows = rows
        var changes = ConversationChanges(previous: SnapshotTailOpLog.fileStamp(fileURL))
        var released = false
        for index in rows.indices {
            let row = rows[index]
            let prior = byID[row.id]
            let original = prior.map { committed[$0] }
            guard original != row else { continue }
            changes.rows.insert(row.id)
            for (send, obligations) in row.settledObligations ?? [:] where obligations["accept"] != nil
                && (original?.agent != row.agent || original?.settledObligations?[send]?["accept"] != obligations["accept"]) {
                changes.deliveries.insert(send)
            }
            if original?.exchanges != row.exchanges { try AgentConversationExchange.validate(row.exchanges, file: fileURL) }
            guard let prior else { continue }
            let old = previous[prior]
            func settle(_ id: String, key: String, accepted: Bool, reason: ObligationPhase.LetGo) {
                var obligation = Experience.Obligation(to: "conversation:" + old.id)
                obligation.phase = accepted ? .accepted : .letGo
                if accepted { obligation.evidence = .init(source: "agents/conversations", id: old.id) }
                else { obligation.reason = reason }
                var settled = rows[index].settledObligations ?? [:]
                settled[id, default: [:]][key] = obligation
                rows[index].settledObligations = settled
            }
            for item in old.queued ?? [] where rows[index].queued?.contains(where: { $0.id == item.id }) != true {
                let promoted = old.queueReservation == item.id && rows[index].operationID == item.id && rows[index].phase == "sending"
                settle(item.id, key: "deliver", accepted: promoted, reason: .cancelled)
                if !promoted {
                    for key in ["accept", "answer"] { settle(item.id, key: key, accepted: false, reason: .cancelled) }
                }
            }
            guard rows[index].agent.hasPrefix("peer:") else { continue }
            let kept = Set((rows[index].exchanges ?? []).map(\.id) + (rows[index].releasing ?? []).map(\.id))
            let letGo = (old.exchanges ?? []).filter { !kept.contains($0.id) }
            if !letGo.isEmpty { rows[index].releasing = (rows[index].releasing ?? []) + letGo; released = true }
        }
        let root = fileURL.deletingLastPathComponent().deletingLastPathComponent()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(rows)
        guard data.count <= 50 * 1024 * 1024 else {
            throw Failure(message: "Saved conversations exceed their storage limit; existing records were preserved.")
        }
        let revision = try DurableFiles.writeDataAtomicDurable(data, to: fileURL, trackingRevision: true)
        recordExperiences(rows, changes: changes, revision: revision, birth: birth)
        do { try AgentConversationLiveStore(dataRoot: root).merge([], records: rows) }
        catch {
            RepairOwed.owe(root, id: "conversation-live", kind: .act,
                operation: "agent.conversation.live", owner: "agents/conversation-live.json",
                words: "Conversation was saved, but its live projection did not settle: " + error.localizedDescription,
                lever: "Repair the named live projection; the saved conversation remains authoritative.")
        }
        AgentConversationRunning.shared.changed()
        if released { Self.release(dataRoot: root) }
    }
}
