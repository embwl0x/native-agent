import Foundation
import GRDB
import PersistenceCore
import SenseCore
import NativeAgentShared
// Blueprint: | `CognitiveSQLiteStore+LivedMoments.swift` | `CognitiveSQLiteStore`: checked `lived_moments` journal and settlement |

extension CognitiveSQLiteStore {
    static func createLivedMomentsSchema(_ db: Database) throws {
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS lived_moments (
                    id TEXT PRIMARY KEY NOT NULL,
                    life TEXT NOT NULL,
                    kind TEXT NOT NULL,
                    lived_at REAL NOT NULL,
                    accepted_at REAL NOT NULL,
                    state TEXT NOT NULL,
                    fold_seq INTEGER,
                    mind_epoch INTEGER NOT NULL,
                    body_epoch INTEGER NOT NULL,
                    input_json TEXT,
                    meaning_json TEXT,
                    parts_json TEXT NOT NULL DEFAULT '{}',
                    reason TEXT,
                    updated_at REAL NOT NULL
                )
                """)
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS lived_moments_state ON lived_moments(state, accepted_at)")
    }

    private static func encoded<T: Encodable>(_ value: T?) throws -> String? {
        guard let value else { return nil }
        return String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    private enum MomentReadFailure: Error, CustomStringConvertible {
        case malformed(String)
        var description: String {
            switch self { case .malformed(let why): return why }
        }
    }

    private static func decoded<T: Decodable>(_ type: T.Type, _ text: String?, column: String) throws -> T? {
        guard let text else { return nil }
        do { return try JSONDecoder().decode(type, from: Data(text.utf8)) }
        catch { throw MomentReadFailure.malformed("\(column): \(error)") }
    }

    private static func checkAdmissionEpochs(_ admission: CognitiveDeferredTurnRecord?, mind: UInt64, body: UInt64) throws {
        guard let admission else { return }
        guard admission.mindEpoch == mind, admission.bodyEpoch == body else {
            throw MomentReadFailure.malformed("input_json: admission epochs disagree with the journal row")
        }
    }

    private static func moment(_ row: Row) throws -> CognitiveLivedMoment {
        let stateText: String = try row.decode(forColumn: "state")
        guard let state = CognitiveMomentState(rawValue: stateText) else {
            throw MomentReadFailure.malformed("unknown moment state: \(stateText)")
        }
        let seq: Int64? = try row.decode(forColumn: "fold_seq")
        let mind: Int64 = try row.decode(forColumn: "mind_epoch")
        let body: Int64 = try row.decode(forColumn: "body_epoch")
        guard mind >= 0, body >= 0, seq.map({ $0 >= 0 }) ?? true else {
            throw CognitiveSQLiteCounterError.outsideStorageRange("lived moment counters")
        }
        let unsettled = state == .owed || state == .meant
        let kind: String = try row.decode(forColumn: "kind")
        guard kind == "turn" else { throw MomentReadFailure.malformed("unsupported moment kind: " + kind) }
        var input: CognitiveMomentInput?
        var meaning: JSONValue?
        if unsettled {
            input = try decoded(CognitiveMomentInput.self, row.decode(forColumn: "input_json"), column: "input_json")
            try checkAdmissionEpochs(input?.deferred, mind: UInt64(mind), body: UInt64(body))
            meaning = try decoded(JSONValue.self, row.decode(forColumn: "meaning_json"), column: "meaning_json")
        }
        if unsettled, kind == "turn" {
            guard input?.turn != nil else { throw MomentReadFailure.malformed("input_json: missing turn") }
            guard state != .owed || (meaning == nil && seq == nil) else {
                throw MomentReadFailure.malformed("owed row already has meaning or a begun fold")
            }
            guard state != .meant || meaning != nil else {
                throw MomentReadFailure.malformed("meaning_json: meant row has no meaning")
            }
        }
        var moment = try CognitiveLivedMoment(
            id: row.decode(forColumn: "id"), life: row.decode(forColumn: "life"), kind: kind,
            livedAt: Date(timeIntervalSince1970: row.decode(forColumn: "lived_at")),
            acceptedAt: Date(timeIntervalSince1970: row.decode(forColumn: "accepted_at")),
            state: state, foldSeq: seq.map { UInt64(max(0, $0)) },
            mindEpoch: UInt64(max(0, mind)), bodyEpoch: UInt64(max(0, body)),
            input: input,
            meaning: meaning)
        let parts: JSONValue? = try decoded(JSONValue.self, row.decode(forColumn: "parts_json"), column: "parts_json")
        guard case .object(let values) = parts else { throw MomentReadFailure.malformed("parts_json: expected an object") }
        moment.recovery = values["recovery"]
        if let progress = values["interpretation"] {
            guard let fields = progress.objectValue else { throw MomentReadFailure.malformed("parts_json: invalid interpretation progress") }
            for (key, value) in fields {
                guard let part = AfterTurnPart(rawValue: key) else { throw MomentReadFailure.malformed("parts_json: unknown interpretation part") }
                moment.partProgress[part] = try JSONDecoder().decode(CognitiveMomentPartProgress.self, from: JSONEncoder().encode(value))
            }
        }
        return moment
    }

    private struct MomentRead: Sendable {
        var id: String
        var moment: CognitiveLivedMoment? = nil
        var failure: String? = nil
    }

    private static func readMoment(_ row: Row) throws -> MomentRead {
        let id: String = try row.decode(forColumn: "id")
        do { return MomentRead(id: id, moment: try moment(row)) }
        catch { return MomentRead(id: id, failure: String(describing: error)) }
    }

    public func refuseUnreadableMoment(_ id: String, why: String) async throws {
        nativeLog("cognition: moment %@ unreadable, payload preserved: %@", id, why)
        await RepairOwed.owe(databaseURL.deletingLastPathComponent().deletingLastPathComponent(),
            id: "cognition.moment.read:" + id, kind: .run, evidence: [.init(source: "lived_moments", id: id)],
            operation: "cognition.moment.read:" + id, owner: "cognition",
            words: "Repair journal row \(id) in cognition/cognition.sqlite. Its payload is preserved: \(why)",
            tap: "Settings → Doctor").value
        try await dbPool.write { db in
            try db.execute(sql: """
                UPDATE lived_moments SET state = 'refused', reason = ?, updated_at = ?
                WHERE id = ? AND state NOT IN ('lived', 'refused')
                """, arguments: [why, Date().timeIntervalSince1970, id])
        }
    }

    private struct EncodedMoment: Sendable {
        let moment: CognitiveLivedMoment
        let input, meaning: String?
    }

    private static func encodedMoment(_ moment: CognitiveLivedMoment) throws -> EncodedMoment {
        guard moment.kind == "turn" else { throw MomentReadFailure.malformed("unsupported moment kind: " + moment.kind) }
        try checkAdmissionEpochs(moment.input?.deferred, mind: moment.mindEpoch, body: moment.bodyEpoch)
        return EncodedMoment(moment: moment, input: try encoded(moment.input), meaning: try encoded(moment.meaning))
    }

    private static func insert(_ db: Database, _ row: EncodedMoment) throws -> Bool {
        let moment = row.moment
        try db.execute(sql: """
            INSERT OR IGNORE INTO lived_moments
            (id, life, kind, lived_at, accepted_at, state, fold_seq, mind_epoch, body_epoch,
             input_json, meaning_json, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [
                moment.id, moment.life, moment.kind, moment.livedAt.timeIntervalSince1970,
                moment.acceptedAt.timeIntervalSince1970, moment.state.rawValue,
                moment.foldSeq.map { try sqliteCounter($0, named: "fold_seq") },
                sqliteCounter(moment.mindEpoch, named: "mind_epoch"), sqliteCounter(moment.bodyEpoch, named: "body_epoch"),
                row.input, row.meaning, Date().timeIntervalSince1970,
            ])
        return db.changesCount > 0
    }

    @discardableResult
    public func recordMoment(_ moment: CognitiveLivedMoment) async throws -> Bool {
        let row = try Self.encodedMoment(moment)
        return try await dbPool.write { db -> Bool in try Self.insert(db, row) }
    }

    public nonisolated func loadMoment(_ id: String) async throws -> CognitiveLivedMoment? {
        let read = try await dbPool.read { db -> MomentRead? in
            try Row.fetchOne(db, sql: "SELECT * FROM lived_moments WHERE id = ?", arguments: [id])
                .map(Self.readMoment)
        }
        if let why = read?.failure {
            try await refuseUnreadableMoment(id, why: why)
            throw MomentReadFailure.malformed(why)
        }
        return read?.moment
    }

    public nonisolated func loadMoments(states: [CognitiveMomentState]) async throws -> [CognitiveLivedMoment] {
        let names = states.map(\.rawValue)
        guard !names.isEmpty else { return [] }
        let marks = Array(repeating: "?", count: names.count).joined(separator: ",")
        let reads = try await dbPool.read { db -> [MomentRead] in
            try Row.fetchAll(db, sql: """
                SELECT * FROM lived_moments WHERE state IN (\(marks))
                ORDER BY fold_seq IS NULL, fold_seq, accepted_at
                """, arguments: StatementArguments(names))
                .map(Self.readMoment)
        }
        var moments: [CognitiveLivedMoment] = []
        for read in reads {
            if let why = read.failure { try await refuseUnreadableMoment(read.id, why: why) }
            else if let moment = read.moment { moments.append(moment) }
        }
        return moments
    }

    public func saveMomentRecovery(_ id: String, recovery: JSONValue) async throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let text = String(decoding: try encoder.encode(recovery), as: UTF8.self)
        try await dbPool.write { db in
            try db.execute(sql: """
                UPDATE lived_moments SET parts_json = json_set(parts_json, '$.recovery', json(?))
                WHERE id = ? AND state IN ('owed', 'meant')
                AND json_extract(parts_json, '$.recovery') IS NOT json(?)
                """, arguments: [text, id, text])
            guard try String.fetchOne(db, sql: "SELECT json_extract(parts_json, '$.recovery') FROM lived_moments WHERE id = ?",
                                      arguments: [id]) == text else {
                throw MomentReadFailure.malformed("Recovery checkpoint was not retained for " + id)
            }
        }
    }

    public nonisolated func momentRouteAnswer(_ route: String) async throws -> String? {
        try await dbPool.read { db in
            try String.fetchOne(db, sql: """
                SELECT json_extract(parts_json, '$.answerID') FROM lived_moments
                WHERE json_extract(parts_json, '$.answeredRoute') = ?
                ORDER BY json_extract(parts_json, '$.answerOrder') DESC LIMIT 1
                """, arguments: [route])
        }
    }

    public func recordMomentAnswer(_ id: String, route: String) async throws {
        let answer = UUID().uuidString
        try await dbPool.write { db in
            let previous = try Int64.fetchOne(db, sql: """
                SELECT COALESCE(MAX(CAST(json_extract(parts_json, '$.answerOrder') AS INTEGER)), 0) FROM lived_moments
                """)
            guard let previous, previous >= 0, previous < Int64.max else {
                throw MomentReadFailure.malformed("Route answer order is outside storage range")
            }
            try db.execute(sql: """
                UPDATE lived_moments SET parts_json = json_set(parts_json,
                    '$.answeredRoute', ?, '$.answerID', ?, '$.answerOrder', ?)
                WHERE id = ?
                """, arguments: [route, answer, previous + 1, id])
            guard db.changesCount == 1 else { throw MomentReadFailure.malformed("Missing answered moment " + id) }
        }
    }

    public func saveMoment(_ moment: CognitiveLivedMoment) async throws {
        let input = try Self.encoded(moment.input)
        let meaning = try Self.encoded(moment.meaning)
        try await dbPool.write { db in
            try db.execute(sql: """
                UPDATE lived_moments SET state = ?, input_json = ?, meaning_json = ?, updated_at = ?
                WHERE id = ? AND state NOT IN (?, ?)
                """, arguments: [moment.state.rawValue, input, meaning, Date().timeIntervalSince1970, moment.id,
                                 CognitiveMomentState.lived.rawValue, CognitiveMomentState.refused.rawValue])
            if db.changesCount == 1, let admission = moment.input?.deferred {
                let matching = try Bool.fetchOne(db, sql: """
                    SELECT mind_epoch = ? AND body_epoch = ? FROM lived_moments WHERE id = ?
                    """, arguments: [Self.sqliteCounter(admission.mindEpoch, named: "mind_epoch"),
                                     Self.sqliteCounter(admission.bodyEpoch, named: "body_epoch"), moment.id])
                guard matching == true else {
                    throw MomentReadFailure.malformed("input_json: admission epochs disagree with the journal row")
                }
            }
        }
    }

    public func settleMoment(_ id: String, as state: CognitiveMomentState, reason: String? = nil) async throws {
        try await dbPool.write { db in
            try db.execute(sql: """
                UPDATE lived_moments SET state = ?, input_json = NULL, meaning_json = NULL,
                    parts_json = json_remove(parts_json, '$.recovery', '$.interpretation'), reason = ?, updated_at = ?
                WHERE id = ? AND state NOT IN (?, ?)
                """, arguments: [state.rawValue, reason, Date().timeIntervalSince1970, id,
                                 CognitiveMomentState.lived.rawValue, CognitiveMomentState.refused.rawValue])
        }
    }

    public func beginFold(_ id: String, part: AfterTurnPart) async throws -> UInt64? {
        try await dbPool.write { db -> UInt64? in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM lived_moments WHERE id = ? AND state = 'meant'",
                                             arguments: [id]) else { return nil }
            let progress = try Self.moment(row).partProgress[part]
            guard progress?.settled != true else { return nil }
            if let existing = progress?.sequence { return existing }
            let seq = try Self.bumpEpoch(db, domain: "fold_seq")
            let encoded = try Self.encoded(CognitiveMomentPartProgress(sequence: seq))
            try db.execute(sql: """
                UPDATE lived_moments SET fold_seq = COALESCE(fold_seq, ?),
                    parts_json = json_set(json_insert(parts_json, '$.interpretation', json('{}')), ?, json(?)),
                    updated_at = ? WHERE id = ?
                """, arguments: [Self.sqliteCounter(seq, named: "fold_seq"), "$.interpretation." + part.rawValue,
                                 encoded, Date().timeIntervalSince1970, id])
            return seq
        }
    }

    package func separateLegacyFold(_ id: String) async throws {
        try await dbPool.write { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM lived_moments WHERE id = ? AND state = 'meant'",
                                             arguments: [id]) else { return }
            let moment = try Self.moment(row)
            guard let sequence = moment.foldSeq, AfterTurnPart.cognition.allSatisfy({ moment.partProgress[$0] == nil }) else { return }
            let progress = CognitiveMomentPartProgress(sequence: sequence, settled: moment.input?.folded == sequence, legacy: true)
            for part in AfterTurnPart.cognition { try Self.writePartProgress(db, id: id, part: part, progress: progress) }
        }
    }

    package nonisolated func pendingFoldSequences(life: String) async throws -> Set<UInt64> {
        try await dbPool.read { db in
            let sequences = try Int64.fetchAll(db, sql: """
                SELECT json_extract(part.value, '$.sequence')
                FROM lived_moments AS moment, json_each(moment.parts_json, '$.interpretation') AS part
                WHERE moment.life = ? AND moment.state = 'meant' AND moment.fold_seq IS NOT NULL
                AND json_extract(part.value, '$.settled') = 0
                AND json_extract(part.value, '$.sequence') IS NOT NULL
                """, arguments: [life])
            return Set(try sequences.map { seq in
                guard let sequence = UInt64(exactly: seq) else { throw MomentReadFailure.malformed("Negative pending fold sequence") }
                return sequence
            })
        }
    }

    public func settleMomentParts(_ id: String, _ parts: [AfterTurnPart]) async throws {
        try await dbPool.write { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM lived_moments WHERE id = ? AND state = 'meant'",
                                             arguments: [id]) else {
                throw MomentReadFailure.malformed("No recorded meaning for " + id)
            }
            let progress = try Self.moment(row).partProgress
            for part in parts where progress[part]?.settled != true {
                var kept = progress[part] ?? CognitiveMomentPartProgress()
                kept.settled = true
                try Self.writePartProgress(db, id: id, part: part, progress: kept)
            }
        }
    }

    private static func writePartProgress(_ db: Database, id: String, part: AfterTurnPart, progress: CognitiveMomentPartProgress) throws {
        let kept = try Self.encoded(progress)
        try db.execute(sql: """
            UPDATE lived_moments SET parts_json = json_set(json_insert(parts_json, '$.interpretation', json('{}')), ?, json(?)),
                updated_at = ? WHERE id = ?
            """, arguments: ["$.interpretation." + part.rawValue, kept, Date().timeIntervalSince1970, id])
    }

    @discardableResult
    public func pruneMoments(settledBefore date: Date) async throws -> Int {
        try await dbPool.write { db -> Int in
            try db.execute(sql: """
                DELETE FROM lived_moments WHERE state IN (?, ?) AND updated_at < ?
                AND input_json IS NULL AND meaning_json IS NULL
                """,
                           arguments: [CognitiveMomentState.lived.rawValue, CognitiveMomentState.refused.rawValue,
                                       date.timeIntervalSince1970])
            return db.changesCount
        }
    }

    public nonisolated func unlivedMomentCount() async throws -> Int {
        try await dbPool.read { db -> Int in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM lived_moments WHERE kind = 'turn' AND state IN ('owed', 'meant')") ?? 0
        }
    }
}
