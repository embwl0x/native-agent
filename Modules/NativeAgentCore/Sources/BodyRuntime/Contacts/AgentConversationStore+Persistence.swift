import NativeAgentShared
import Foundation
import GRDB
import NativeAgentCore
import PersistenceCore
import MacNerves
import MindCore
import SenseCore
// Blueprint: | `AgentConversationStore+Persistence.swift` | One row per conversation and one per exchange (`RowStore`), each written only when it changed and all of a save in one transaction; the rows as they stand held once per state of the file; a conversation let go stays as a row marked gone; what waited in another life of the data folder is stopped once, at launch |

extension AgentConversationStore {
    func reconcileDeniedApprovals(_ rows: inout [AgentConversationRecord]) throws -> Bool {
        let held = rows.indices.filter {
            guard case .object(let receipt)? = rows[$0].receipt else { return false }
            return receipt["approvalId"] != nil && AgentConversationRecord.approvalWaits(receipt["status"]?.stringValue ?? "")
        }
        let ledgerHeld = rows.indices.filter { rows[$0].exchanges?.contains { $0.approvalId != nil && AgentConversationRecord.approvalWaits(
            $0.status) } == true }
        guard !held.isEmpty || !ledgerHeld.isEmpty else { return false }
        let approvals = try ApprovalInbox.loadApprovalRowsChecked(
            at: root.appendingPathComponent("workflows/approvals/requests.json"))
        var decisions: [String: String] = [:]
        for approval in approvals {
            guard case .object(let fields) = approval, case .string(let id)? = fields["id"], fields["status"] == .string("resolved"),
                  case .string(let status)? = fields["decision"], status == "denied" || status == "canceled" else { continue }
            decisions[id] = status
        }
        guard !decisions.isEmpty else { return false }
        var changed = false
        for i in ledgerHeld {
            guard var history = rows[i].exchanges else { continue }
            for index in history.indices where history[index].id != rows[i].operationID && AgentConversationRecord.approvalWaits(history[index].status) {
                guard let card = history[index].approvalId, let status = decisions[card] else { continue }
                history[index].status = status; history[index].phase = "ready"
                if history[index].settledAt == nil { history[index].settledAt = Date() }
                changed = true
            }
            rows[i].exchanges = history
        }
        for i in held {
            guard case .string(let card)? = rows[i].receiptField("approvalId"), let status = decisions[card] else { continue }
            let outcome: ToolNotRunStatus = status == "denied" ? .personDenied : .approvalCanceled
            rows[i].receipt = .object(["status": .string(status), "sent": .bool(false), "completed": .bool(false),
                "approvalId": .string(card), "detail": .string(outcome.sentence())])
            rows[i].phase = "ready"; rows[i].automaticRead = false; rows[i].nextReadAt = nil; rows[i].deliveryState = nil
            Self.absorbExchange(into: &rows[i])
            changed = true
        }
        return changed
    }

    func select(_ rows: [AgentConversationRecord], scope: String, agent: String, label: String?) throws -> AgentConversationRecord? {
        let matches = rows.filter { $0.agent == agent && ($0.scopeSessionID == scope || $0.id == label) }
        if let label { return try Self.named(label, in: matches) }
        if let held = Self.ownThread(scope: scope, agent: agent) {
            return matches.filter { $0.conversationID == held }.max { $0.updatedAt < $1.updatedAt }
        }
        return matches.first(where: { $0.selected }) ?? matches.max { $0.updatedAt < $1.updatedAt }
    }

    static let relativePath = "agents/conversations.sqlite"

    var root: URL { fileURL.deletingLastPathComponent().deletingLastPathComponent() }
    private var kept: RowStore { RowStore.at(fileURL, Self.shape(root)) }

    func locked<T>(_ work: (inout [AgentConversationRecord], [AgentConversationRecord]) throws -> T) throws -> T {
        try holding {
            let committed = try loadCommitted()
            var rows = committed
            return try work(&rows, committed)
        }
    }

    private func holding<T>(_ work: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        return try CredentialFileLock.withLock(fileURL, work)
    }

    private static let standing = StampedMemo<URL, [AgentConversationRecord]>(capacity: 4)

    func loadCommitted() throws -> [AgentConversationRecord] {
        try Self.standing.value(for: fileURL, stamps: { [SnapshotTailOpLog.fileStamp(fileURL)] }) {
            try kept.read(Self.rows) ?? []
        }
    }

    func reading<Value>(_ body: (Database) throws -> Value) throws -> Value? { try kept.read(body) }

    @discardableResult
    func writing<Value>(_ rows: [AgentConversationRecord]? = nil, _ body: (Database) throws -> Value) throws -> Value {
        try holding {
            let after = try rows ?? loadCommitted()
            let value = try kept.write(body)
            Self.standing.keep(after, for: fileURL, stamps: [SnapshotTailOpLog.fileStamp(fileURL)])
            return value
        }
    }

    private static func rows(_ db: Database) throws -> [AgentConversationRecord] {
        let decoder = JSONDecoder()
        var exchanges: [String: [AgentConversationExchange]] = [:]
        let said = try Row.fetchCursor(db, sql: "SELECT conversation, row FROM exchange ORDER BY conversation, place")
        while let row = try said.next() {
            let conversation: String = row["conversation"], data: Data = row["row"]
            exchanges[conversation, default: []].append(try decoder.decode(AgentConversationExchange.self, from: data))
        }
        return try Data.fetchAll(db, sql: "SELECT row FROM conversation WHERE NOT gone ORDER BY seq").map { data in
            var row = try decoder.decode(AgentConversationRecord.self, from: data)
            row.exchanges = exchanges[row.id]
            return row
        }
    }

    static func put(_ row: AgentConversationRecord, was old: AgentConversationRecord?, in db: Database) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var bare = row, before = old
        bare.exchanges = nil; before?.exchanges = nil
        if old == nil {
            try db.execute(sql: "INSERT INTO conversation(id, gone, row) VALUES (?, 0, ?)", arguments: [row.id, try encoder.encode(bare)])
        } else if bare != before {
            try db.execute(sql: "UPDATE conversation SET row = ? WHERE id = ? AND NOT gone", arguments: [try encoder.encode(bare), row.id])
        }
        let now = row.exchanges ?? [], then = old?.exchanges ?? []
        var mayRemove = then.count > now.count
        for (place, exchange) in now.enumerated() where !then.indices.contains(place) || then[place] != exchange {
            if then.indices.contains(place), then[place].id != exchange.id { mayRemove = true }
            try db.execute(sql: """
                INSERT INTO exchange(conversation, id, place, row) VALUES (?, ?, ?, ?)
                ON CONFLICT(conversation, id) DO UPDATE SET place = excluded.place, row = excluded.row
                """, arguments: [row.id, exchange.id, place, try encoder.encode(exchange)])
        }
        guard mayRemove else { return }
        let ids = Set(now.map(\.id))
        for exchange in then where !ids.contains(exchange.id) {
            try db.execute(sql: "DELETE FROM exchange WHERE conversation = ? AND id = ?", arguments: [row.id, exchange.id])
        }
    }

    private static func letGo(_ row: AgentConversationRecord, in db: Database) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try db.execute(sql: "UPDATE conversation SET gone = 1, row = ? WHERE id = ? AND NOT gone", arguments: [try encoder.encode(row), row.id])
        try db.execute(sql: "DELETE FROM exchange WHERE conversation = ?", arguments: [row.id])
    }

    func gone() throws -> [AgentConversationRecord] {
        (try kept.read { try Data.fetchAll($0, sql: "SELECT row FROM conversation WHERE gone ORDER BY seq") } ?? []).compactMap {
            do { return try JSONDecoder().decode(AgentConversationRecord.self, from: $0) }
            catch {
                nativeLog("AgentConversationStore: a conversation let go earlier does not read and stays in %@: %@", fileURL.path, String(describing: error))
                return nil
            }
        }
    }

    func stopOtherLives(_ rows: inout [AgentConversationRecord]) throws {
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
    }

    static func wearTakenNames(_ rows: inout [AgentConversationRecord], where changed: (AgentConversationRecord) -> Bool = { _ in true }) {
        for i in rows.indices where rows[i].takenName != true && rows[i].conversationID != nil && changed(rows[i]) {
            guard let name = takenName(rows[i].conversationID, agent: rows[i].agent, in: rows) else { continue }
            (rows[i].label, rows[i].takenName) = (name, true)
        }
    }

    func save(_ rows: [AgentConversationRecord], committed: [AgentConversationRecord],
              birth: (id: String, sources: [String], cause: String)? = nil) throws {
        guard rows != committed else { return }
        let before = Dictionary(uniqueKeysWithValues: committed.map { ($0.id, $0) })
        var rows = rows
        Self.wearTakenNames(&rows) { before[$0.id] != $0 }
        var changes = ConversationChanges(previous: SnapshotTailOpLog.fileStamp(fileURL))
        for index in rows.indices {
            let row = rows[index], old = before[row.id]
            guard old != row else { continue }
            changes.rows.insert(row.id)
            for (send, obligations) in row.settledObligations ?? [:] where obligations["accept"] != nil
                && (old?.agent != row.agent || old?.settledObligations?[send]?["accept"] != obligations["accept"]) {
                changes.deliveries.insert(send)
            }
            if !["sending", "waiting"].contains(row.phase) { rows[index].live = nil }
            guard let old else { continue }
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
        }
        let ids = Set(rows.map(\.id)), saved = rows
        try writing(saved) { db in
            for row in saved where changes.rows.contains(row.id) { try Self.put(row, was: before[row.id], in: db) }
            for row in committed where !ids.contains(row.id) { try Self.letGo(row, in: db) }
        }
        let changed = saved.filter { changes.rows.contains($0.id) }
        AgentConversationLives.settle(changed, root: root)
        var sessions = Set<String>()
        for row in changed + committed.filter({ !ids.contains($0.id) }) {
            let old = before[row.id]
            guard row.exchanges != old?.exchanges || row.queued != old?.queued || row.settledObligations != old?.settledObligations
                || row.live?.firstActivityAt != old?.live?.firstActivityAt || row.phase != old?.phase || row.stop != old?.stop || !ids.contains(row.id) else { continue }
            sessions.insert(row.scopeSessionID)
            for exchange in row.exchanges ?? [] { sessions.insert(exchange.scopeSessionID ?? row.scopeSessionID) }
            for item in row.queued ?? [] { sessions.insert(item.scopeSessionID ?? row.scopeSessionID) }
        }
        for session in sessions { AgentMessageStanding.Moved.post(session) }
        recordExperiences(saved, changes: changes, revision: SnapshotTailOpLog.fileStamp(fileURL), birth: birth)
        AgentConversationRunning.shared.changed()
        if saved.contains(where: { changes.rows.contains($0.id) && $0.wordsMayLeave }) { Self.release(dataRoot: root) }
    }
}
