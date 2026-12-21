import Foundation
import GRDB
import NativeAgentShared
// Blueprint: | `ExperienceStore+AttentionSettlement.swift` | Checked attention membership, reading claims and atomic terminal settlement. |

extension ExperienceStore {
    func attentionBatch(_ id: String, on route: String) throws -> Attention.BatchState? {
        try database().read { try Self.attentionBatch(id, on: route, in: $0) }
    }

    func attentionBatches(on route: String, openOnly: Bool = false) throws -> [Attention.BatchState] {
        try database().read { db in
            let ids = try Self.attentionBatchIDs(on: route, openOnly: openOnly, in: db)
            guard !ids.isEmpty else { return [] }
            let records = try Self.attentionRecords(ids, in: db)
            return try ids.map { id in
                guard let state = try Self.attentionBatch(id, on: route, records: records) else { throw LawError.unknown(id) }
                return state
            }
        }
    }

    nonisolated func attentionOwed(by checkpoint: TurnCheckpoint) throws -> Bool {
        let ids = try checkpoint.attentionBatchIDs()
        let route = checkpoint.sessionId
        guard !ids.isEmpty else { return false }
        return try readRecorded { db in
            var required = false
            for id in ids {
                let state = try Self.requireAttentionBatch(id, on: route, in: db)
                if state.end == nil, id == checkpoint.attentionBatchID || state.reader == checkpoint.turnId
                    || checkpoint.attentionDeliveries?.contains(id) == true { required = true }
            }
            return required
        }
    }

    func acceptAttentionBatch(_ batch: Attention.Batch) throws -> Attention.Batch {
        let row = try Self.attentionDetail(batch, kind: Attention.batchKind, key: batch.deliveryID, on: batch.route)
        return try write(durable: true, changesExperiences: false) { db in
            if let existing = try Self.attentionBatch(batch.deliveryID, on: batch.route, in: db) {
                guard existing.batch == batch else { throw LawError.reused(batch.deliveryID) }
                return existing.batch
            }
            guard !batch.deliveryID.isEmpty, !batch.route.isEmpty, !batch.digest.isEmpty,
                  batch.members.allSatisfy({ !$0.isEmpty }), Set(batch.members).count == batch.members.count else {
                throw LawError.reused(batch.deliveryID)
            }
            if !batch.members.isEmpty {
                try Self.requireUnclaimed(Set(batch.members), on: batch.route, in: db)
                for id in batch.members {
                    let (member, key) = try Self.attentionMember(id, on: batch.route, in: db)
                    guard member.owes[key]?.phase.isSettled != true else { throw LawError.otherAttempt(id, batch.route) }
                }
            }
            _ = try Self.insert(row, db)
            return batch
        }
    }

    func claimAttentionBatch(_ batch: Attention.Batch, reader: String, spending: (id: String, evidence: Experience.Ref)?) throws -> Bool {
        let row = try Self.attentionDetail(reader, kind: Attention.batchClaimKind,
            key: Self.attentionKey(Attention.batchClaimKind, batch.deliveryID), on: batch.route)
        let result = try write(durable: true) { db -> (Bool, Experience?) in
            let state = try Self.requireAttentionBatch(batch.deliveryID, on: batch.route, in: db)
            guard state.batch == batch, !reader.isEmpty else { throw LawError.reused(batch.deliveryID) }
            guard state.end == nil else { return (false, nil) }
            if let held = state.reader { return (held == reader, nil) }
            var moved: Experience?
            if let spending, !batch.members.contains(spending.id) { throw LawError.unknown(spending.id) }
            for id in batch.members {
                let (member, key) = try Self.attentionMember(id, on: batch.route, in: db)
                if let spending, id == spending.id {
                    guard member.owes[key]?.phase == .owed else { return (false, nil) }
                    moved = try Self.acceptAttention(member, key: key, evidence: spending.evidence, in: db)
                } else if member.owes[key]?.phase.isSettled == true {
                    throw LawError.otherAttempt(id, batch.route)
                }
            }
            _ = try Self.insert(row, db)
            return (true, moved)
        }
        if let moved = result.1 {
            changed()
            wrote(moved)
        }
        return result.0
    }

    func releaseAttentionClaim(_ batch: Attention.Batch, reader: String) throws {
        try write(durable: true, changesExperiences: false) { db in
            let state = try Self.requireAttentionBatch(batch.deliveryID, on: batch.route, in: db)
            guard state.batch == batch, state.reader == reader, state.end == nil, state.verdict == nil else {
                throw LawError.otherAttempt(batch.deliveryID, reader)
            }
            try db.execute(sql: "DELETE FROM detail WHERE once = ?",
                arguments: [Self.attentionKey(Attention.batchClaimKind, batch.deliveryID)])
        }
    }

    func retainAttentionVerdict(_ batch: Attention.Batch, reader: String, end: Attention.BatchEnd) throws {
        try write(durable: true, changesExperiences: false) { db in
            let state = try Self.requireAttentionBatch(batch.deliveryID, on: batch.route, in: db)
            guard state.batch == batch, state.reader == reader, end.deliveryID == batch.deliveryID else {
                throw LawError.otherAttempt(batch.deliveryID, reader)
            }
            if let saved = state.end ?? state.verdict {
                guard saved == end else { throw LawError.secondOutcome(batch.deliveryID) }
                return
            }
            _ = try Self.insert(Self.attentionDetail(end, kind: Attention.batchVerdictKind,
                key: Self.attentionKey(Attention.batchVerdictKind, batch.deliveryID), on: batch.route), db)
        }
    }

    func finishAttention(_ ids: [String], by evidence: Experience.Ref, batch: Attention.Batch? = nil, reader: String? = nil,
                         status: Attention.BatchEnd.Status = .completed, terminal: Experience? = nil) throws {
        let moved = try write(durable: true) { db -> [Experience] in
            let detail: Detail?
            if let batch {
                let state = try Self.requireAttentionBatch(batch.deliveryID, on: batch.route, in: db)
                guard state.batch == batch, state.reader == reader, ids == batch.members else {
                    throw LawError.otherAttempt(batch.deliveryID, batch.route)
                }
                let end = Attention.BatchEnd(deliveryID: batch.deliveryID, status: status, evidence: evidence)
                if let saved = state.end {
                    guard saved == end else { throw LawError.secondOutcome(batch.deliveryID) }
                    if let terminal { _ = try Self.begin(terminal, in: db, requireExisting: true) }
                    return []
                }
                guard status == .stopped || reader != nil else { throw LawError.otherAttempt(batch.deliveryID, batch.route) }
                if let verdict = state.verdict, verdict != end { throw LawError.secondOutcome(batch.deliveryID) }
                detail = try Self.attentionDetail(end, kind: Attention.batchEndKind,
                    key: Self.attentionKey(Attention.batchEndKind, batch.deliveryID), on: batch.route)
            } else { detail = nil }
            var moved: [Experience] = []
            if var born = try terminal.flatMap({ try Self.begin($0, in: db) }) {
                born.updatedAt = born.at
                born.sequence = 0
                moved.append(born)
            }
            for id in ids {
                let (member, key) = try Self.attentionMember(id, on: batch?.route, in: db)
                guard status == .completed else { continue }
                if batch == nil, member.owes[key]?.phase.isSettled == false {
                    try Self.requireUnclaimed([id], on: member.happening?.route ?? Attention.stream, in: db)
                }
                if let accepted = try Self.acceptAttention(member, key: key, evidence: evidence, in: db) { moved.append(accepted) }
            }
            if let detail { _ = try Self.insert(detail, db) }
            return moved
        }
        if !moved.isEmpty { changed() }
        for experience in moved { wrote(experience) }
    }

    private static func requireUnclaimed(_ members: Set<String>, on route: String, in db: Database) throws {
        for id in try attentionBatchIDs(on: route, openOnly: true, in: db) {
            let held = try requireAttentionBatch(id, on: route, in: db).batch
            guard members.isDisjoint(with: held.members) else { throw LawError.otherAttempt(id, route) }
        }
    }

    private static func attentionMember(_ id: String, on route: String?, in db: Database) throws -> (Experience, String) {
        guard let member = try fold(db, matching: "experience.id = ?", arguments: [id]).first,
              member.kind == .happening, let happening = member.happening,
              route == nil || (happening.route ?? Attention.stream) == route else { throw Attention.RecordError.missingHappening(id) }
        let key = happening.destination
        if happening.owed, member.owes[key] == nil { throw LawError.unknownObligation(id, key) }
        return (member, key)
    }

    private static func acceptAttention(_ member: Experience, key: String, evidence: Experience.Ref, in db: Database) throws -> Experience? {
        guard let obligation = member.owes[key], !obligation.phase.isSettled else { return nil }
        return try append([.obligation(key: key, phase: .accepted, attempt: obligation.attempt, evidence: evidence)],
            to: member.id, from: member, in: db)
    }

    private static func attentionKey(_ kind: String, _ id: String) -> String { kind + ":" + id }

    private static func attentionDetail<Value: Encodable>(_ value: Value, kind: String, key: String, on route: String) throws -> Detail {
        let row = try JSONEncoder().encode(value)
        guard row.count <= maxRowBytes else { throw DetailError.tooLarge(kind, row.count) }
        return Detail(source: Attention.detailSource, at: Date(), subject: route, kind: kind, row: row, once: key)
    }

    private static func attentionBatchIDs(on route: String, openOnly: Bool, in db: Database) throws -> [String] {
        if let orphan = try Int64.fetchOne(db, sql: """
            SELECT receipt.seq FROM detail AS receipt
            LEFT JOIN detail AS batch ON batch.once = substr(receipt.once, length(receipt.kind) + 2)
                AND receipt.once = receipt.kind || ':' || batch.once AND batch.source = receipt.source
                AND batch.subject = receipt.subject AND batch.kind = ?
            WHERE receipt.source = ? AND receipt.subject = ? AND receipt.kind IN (?, ?, ?) AND batch.seq IS NULL LIMIT 1
            """, arguments: [Attention.batchKind, Attention.detailSource, route, Attention.batchClaimKind,
                Attention.batchEndKind, Attention.batchVerdictKind]) {
            throw Attention.RecordError.malformedDetail(orphan, "Reading claim or terminal has no batch")
        }
        let rows = try Row.fetchAll(db, sql: """
            SELECT batch.seq, batch.once FROM detail AS batch
            LEFT JOIN detail AS terminal ON terminal.once = ? || ':' || batch.once
            WHERE batch.source = ? AND batch.kind = ? AND batch.subject = ? AND (? = 0 OR NOT coalesce(
                terminal.source = batch.source AND terminal.subject = batch.subject AND terminal.kind = ?
                AND CASE WHEN json_valid(terminal.row, 5) THEN
                    terminal.row ->> '$.deliveryID' = batch.once AND terminal.row ->> '$.status' IN ('completed', 'stopped')
                    AND json_type(terminal.row, '$.evidence.source') = 'text' AND json_type(terminal.row, '$.evidence.id') = 'text'
                ELSE 0 END, 0))
            ORDER BY batch.seq
            """, arguments: [Attention.batchEndKind, Attention.detailSource, Attention.batchKind, route, openOnly, Attention.batchEndKind])
        return try rows.map { row in
            guard let id: String = row["once"] else { throw Attention.RecordError.malformedDetail(row["seq"], "Batch has no identity") }
            return id
        }
    }

    private static func requireAttentionBatch(_ id: String, on route: String, in db: Database) throws -> Attention.BatchState {
        guard let state = try attentionBatch(id, on: route, in: db) else { throw LawError.unknown(id) }
        return state
    }

    private static func attentionBatch(_ id: String, on route: String, in db: Database) throws -> Attention.BatchState? {
        try attentionBatch(id, on: route, records: attentionRecords([id], in: db))
    }

    private static func attentionRecords(_ ids: [String], in db: Database) throws -> [String: Detail] {
        let keys = ids.flatMap { id in
            [id, attentionKey(Attention.batchClaimKind, id), attentionKey(Attention.batchEndKind, id),
                attentionKey(Attention.batchVerdictKind, id)]
        }
        let rows = try Row.fetchCursor(db, sql: "SELECT \(detailColumns) FROM detail WHERE once IN (SELECT value FROM json_each(?))",
            arguments: [String(decoding: try JSONEncoder().encode(keys), as: UTF8.self)])
        var records: [String: Detail] = [:]
        while let row = try rows.next() {
            let detail = Detail(row: row)
            guard let key = detail.once, records.updateValue(detail, forKey: key) == nil else {
                throw Attention.RecordError.malformedDetail(detail.seq, "Ambiguous attention key")
            }
        }
        return records
    }

    private static func attentionBatch(_ id: String, on route: String, records: [String: Detail]) throws -> Attention.BatchState? {
        func read<Value: Decodable>(_ type: Value.Type, kind: String, key: String) throws -> Value? {
            guard let detail = records[key], detail.once?.utf8.elementsEqual(key.utf8) == true else { return nil }
            guard detail.source == Attention.detailSource, detail.kind == kind, detail.subject == route else { throw LawError.reused(key) }
            do { return try decoder.decode(type, from: detail.row) }
            catch { throw Attention.RecordError.malformedDetail(detail.seq, error.localizedDescription) }
        }
        let batch = try read(Attention.Batch.self, kind: Attention.batchKind, key: id)
        let reader = try read(String.self, kind: Attention.batchClaimKind, key: attentionKey(Attention.batchClaimKind, id))
        let end = try read(Attention.BatchEnd.self, kind: Attention.batchEndKind, key: attentionKey(Attention.batchEndKind, id))
        let verdict = try read(Attention.BatchEnd.self, kind: Attention.batchVerdictKind, key: attentionKey(Attention.batchVerdictKind, id))
        guard let batch else {
            guard reader == nil, end == nil, verdict == nil else { throw LawError.unknown(id) }
            return nil
        }
        guard batch.deliveryID == id, batch.route == route, !id.isEmpty, !batch.digest.isEmpty,
              batch.members.allSatisfy({ !$0.isEmpty }), Set(batch.members).count == batch.members.count,
              reader?.isEmpty != true, end.map({ $0.deliveryID == id }) != false,
              verdict.map({ $0.deliveryID == id && reader != nil && (end == nil || end == $0) }) != false else { throw LawError.reused(id) }
        return .init(batch: batch, reader: reader, end: end, verdict: verdict)
    }
}
