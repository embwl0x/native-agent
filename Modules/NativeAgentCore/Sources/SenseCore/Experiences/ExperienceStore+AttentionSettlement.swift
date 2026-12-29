import Foundation
import GRDB
import NativeAgentShared
// Blueprint: | `ExperienceStore+AttentionSettlement.swift` | Checked attention membership, reading claims and atomic terminal settlement. |

extension ExperienceStore {
    @concurrent package nonisolated func returnBatch(_ id: String) async throws -> (batch: Attention.Batch, ended: Date?)? {
        try await reading { db in
            let records = try Self.attentionRecords([id], in: db)
            guard let row = records[id], row.kind == Attention.batchKind else { return nil }
            guard let state = try Self.attentionBatch(id, on: row.subject, records: records) else { return nil }
            return (state.batch, records[Self.attentionKey(Attention.batchEndKind, id)]?.at)
        }
    }

    @concurrent nonisolated func attentionBatch(_ id: String, on route: String) async throws -> Attention.BatchState? {
        try await reading { try Self.attentionBatch(id, on: route, in: $0) }
    }

    @concurrent nonisolated func attentionBatches(on route: String, openOnly: Bool = false) async throws -> [Attention.BatchState] {
        try await reading { db in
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
        return try write(durable: true) { db in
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
                try Self.checkUnsettled(batch, in: db)
            }
            _ = try Self.insert(row, db)
            return batch
        }
    }

    func claimAttentionBatch(_ batch: Attention.Batch, reader: String) throws -> Bool {
        let row = try Self.attentionDetail(reader, kind: Attention.batchClaimKind,
            key: Self.attentionKey(Attention.batchClaimKind, batch.deliveryID), on: batch.route)
        return try write(durable: true) { db in
            let state = try Self.requireAttentionBatch(batch.deliveryID, on: batch.route, in: db)
            guard state.batch == batch, !reader.isEmpty else { throw LawError.reused(batch.deliveryID) }
            guard state.end == nil else { return false }
            if let held = state.reader { return held == reader }
            try Self.checkUnsettled(batch, in: db)
            _ = try Self.insert(row, db)
            return true
        }
    }

    func releaseAttentionClaim(_ batch: Attention.Batch, reader: String) throws {
        try write(durable: true) { db in
            let state = try Self.requireAttentionBatch(batch.deliveryID, on: batch.route, in: db)
            guard state.batch == batch, state.reader == reader, state.end == nil, state.verdict == nil else {
                throw LawError.otherAttempt(batch.deliveryID, reader)
            }
            try db.execute(sql: "DELETE FROM detail WHERE once = ?",
                arguments: [Self.attentionKey(Attention.batchClaimKind, batch.deliveryID)])
        }
    }

    func retainAttentionVerdict(_ batch: Attention.Batch, reader: String, end: Attention.BatchEnd) throws {
        try write(durable: true) { db in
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

    package static let readingKind = "attention.read"
    package static let readClaim = "read"
    package static let comparedClaim = "read:compared"
    package static let unavailableClaim = "read:unavailable"

    private static func releaseReading(_ id: String, in db: Database) throws {
        try db.execute(sql: "DELETE FROM detail WHERE source = ? AND subject = ? AND kind = ?",
                       arguments: [Attention.detailSource, id, readingKind])
    }

    package func forgetReadings(before epoch: UInt64) throws {
        _ = try write(durable: true, moved: { $0 }) { db -> [Experience] in
            let ids = try String.fetchAll(db, sql: """
                SELECT DISTINCT subject FROM detail WHERE source = ? AND kind = ?
                AND (CASE WHEN json_valid(row, 5) THEN row ->> '$.epoch' END) IS NOT ?
                """, arguments: [Attention.detailSource, Self.readingKind, String(epoch)])
            return try Self.abandonReadings(ids, in: db)
        }
    }

    static func abandonReadings(_ ids: [String], in db: Database) throws -> [Experience] {
        try ids.compactMap { id in
            try releaseReading(id, in: db)
            guard let thought = try fold(db, matching: "experience.id = ?", arguments: [id]).first else { return nil }
            return try endReading(thought, compared: false, in: db)
        }
    }

    private static func endReading(_ thought: Experience, compared: Bool, in db: Database) throws -> Experience? {
        guard thought.kind == .thought, thought.claims.contains(where: { $0.claim == readClaim }),
              !thought.claims.contains(where: { $0.claim == comparedClaim || $0.claim == unavailableClaim }) else { return nil }
        let claim = Experience.Claim(claim: compared ? comparedClaim : unavailableClaim, evidence: [])
        return try append([.claim(claim)], to: thought.id, from: thought, in: db)
    }

    package func settleReading(_ id: String, compared: Bool) throws {
        _ = try write(durable: true, moved: { $0.map { [$0] } ?? [] }) { db -> Experience? in
            guard let current = try Self.fold(db, matching: "experience.id = ?", arguments: [id]).first else { throw LawError.unknown(id) }
            try Self.releaseReading(id, in: db)
            return try Self.endReading(current, compared: compared, in: db)
        }
    }

    func finishAttention(_ ids: [String], by evidence: Experience.Ref, batch: Attention.Batch? = nil, reader: String? = nil,
                         status: Attention.BatchEnd.Status = .completed, terminal: Experience? = nil) throws {
        let settled = try write(durable: true, moved: { $0.moved }) { db -> (moved: [Experience], ended: Bool) in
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
                    return ([], false)
                }
                guard status == .stopped || reader != nil else { throw LawError.otherAttempt(batch.deliveryID, batch.route) }
                if let verdict = state.verdict, verdict != end { throw LawError.secondOutcome(batch.deliveryID) }
                if batch.route == Attention.stream, terminal?.claims.contains(where: { $0.claim == Self.readClaim }) != true {
                    try Self.releaseReading(batch.deliveryID, in: db)
                }
                detail = try Self.attentionDetail(end, kind: Attention.batchEndKind,
                    key: Self.attentionKey(Attention.batchEndKind, batch.deliveryID), on: batch.route)
            } else { detail = nil }
            var moved: [Experience] = []
            if let born = try terminal.flatMap({ try Self.begin($0, in: db) }) { moved.append(born) }
            var seen = Set<String>(), unclaimed: [String: Set<String>] = [:]
            var pending: [(Experience, Change)] = []
            for member in try Self.happenings(ids, on: batch?.route, in: db) where seen.insert(member.id).inserted {
                let key = try Self.destination(of: member)
                guard status == .completed, let obligation = member.owes[key], !obligation.phase.isSettled else { continue }
                if batch == nil { unclaimed[member.happening?.route ?? Attention.stream, default: []].insert(member.id) }
                pending.append((member, .obligation(key: key, phase: .accepted, attempt: obligation.attempt, evidence: evidence)))
            }
            for (route, members) in unclaimed { try Self.requireUnclaimed(members, on: route, in: db) }
            for (member, change) in pending {
                if let accepted = try Self.append([change], to: member.id, from: member, in: db) { moved.append(accepted) }
            }
            if let detail { _ = try Self.insert(detail, db) }
            return (moved, detail != nil)
        }
        if settled.ended, settled.moved.isEmpty { tell([]) }
    }

    private static func requireUnclaimed(_ members: Set<String>, on route: String, in db: Database) throws {
        for id in try attentionBatchIDs(on: route, openOnly: true, in: db) {
            let held = try requireAttentionBatch(id, on: route, in: db).batch
            guard members.isDisjoint(with: held.members) else { throw LawError.otherAttempt(id, route) }
        }
    }

    private static func checkUnsettled(_ batch: Attention.Batch, in db: Database) throws {
        for member in try happenings(batch.members, on: batch.route, in: db) {
            let key = try destination(of: member)
            if member.owes[key]?.phase.isSettled == true { throw LawError.otherAttempt(member.id, batch.route) }
        }
    }

    private static func destination(of member: Experience) throws -> String {
        guard let happening = member.happening else { throw Attention.RecordError.missingHappening(member.id) }
        let key = happening.destination
        if happening.owed, member.owes[key] == nil { throw LawError.unknownObligation(member.id, key) }
        return key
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
