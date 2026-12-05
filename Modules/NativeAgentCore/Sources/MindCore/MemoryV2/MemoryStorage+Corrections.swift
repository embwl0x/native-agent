import Foundation
import NativeAgentShared
import GRDB
import PersistenceCore
// Blueprint: | `MemoryStorage+Corrections.swift` | `MemoryStorage`, `correctionMoments`: idempotent canonical correction occurrences; session-and-time read |

public struct CorrectionMoment: Sendable, Equatable {
    public let session: String?
    public let at: Date
}

extension MemoryStorage {
    struct CorrectionOccurrence: Sendable {
        let memory: StoredMemory
        let originID: String
        let at: String
        let date: Date
        let sessionID: String?
        let history: String?
    }

    @discardableResult
    static func recordCorrectionOccurrence(metadata: JSONValue?, rowID: String, createdAt: String, on id: String,
                                           proposal: Bool = false, in db: Database) throws -> Bool {
        guard case .object(let metadata)? = metadata, metadata["kind"] == .string("correction") else { return false }
        let at: String
        if let supplied = metadata["turn_at"] {
            guard case .string(let value) = supplied else {
                throw MemoryStorageError.invalidTemporalEvidence("correction turn_at must be an ISO-8601 timestamp")
            }
            at = value
        } else {
            // A save without a turn has its own row identity and insert time.
            at = createdAt
        }
        guard let date = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(at) else {
            throw MemoryStorageError.invalidTemporalEvidence("correction occurrence time is not ISO-8601")
        }
        func string(_ key: String) throws -> String? {
            guard let supplied = metadata[key] else { return nil }
            guard case .string(let value) = supplied, !value.isEmpty else {
                throw MemoryStorageError.invalidTemporalEvidence("correction \(key) must be a nonempty string")
            }
            return value
        }
        let session = try string("session_id")
        let history = try string("history")
        let turn = try string("turn_id")
        let identity: [String]
        if let session, let history { identity = ["message", session, history] }
        else if let turn { identity = ["turn", turn] }
        else if metadata["turn_at"] != nil {
            throw MemoryStorageError.invalidTemporalEvidence("dated correction requires its message or turn identity")
        } else { identity = ["memory", rowID] }
        let origin = identity.map { "\($0.utf8.count):\($0)" }.joined()
        // These are the two canonical transaction owners, never input SQL.
        let table = proposal ? "correction_proposal_occurrences" : "correction_occurrences"
        let owner = proposal ? "proposal_id" : "memory_id"
        if let prior = try Row.fetchOne(db, sql: """
            SELECT occurred_at, session_id, history FROM \(table)
            WHERE \(owner) = ? AND origin_id = ?
            """, arguments: [id, origin]) {
            let priorDate: Double = try prior.decode(forColumn: "occurred_at")
            let priorSession: String? = try prior.decode(forColumn: "session_id")
            let priorHistory: String? = try prior.decode(forColumn: "history")
            guard priorDate == date.timeIntervalSince1970, priorSession == session, priorHistory == history else {
                throw MemoryStorageError.invalidTemporalEvidence("correction origin already has different occurrence evidence")
            }
            return false
        }
        try db.execute(sql: """
            INSERT INTO \(table) (\(owner), origin_id, at, occurred_at, session_id, history)
            VALUES (?, ?, ?, ?, ?, ?)
            """, arguments: [id, origin, at, date.timeIntervalSince1970, session, history])
        return true
    }

    static func recordProposedCorrection(_ proposal: StoredProposal, on id: String, in db: Database) throws {
        try recordCorrectionOccurrence(metadata: proposal.metadata, rowID: proposal.id, createdAt: proposal.stagedAt,
                                       on: id, proposal: true, in: db)
    }

    func repeatCorrection(id: String, source: String, metadata: JSONValue, context: MemoryWriteContext) async throws {
        let metadata = try context.stamping(metadata, dataRoot: dataRoot)
        let tombstones = tombstoneIndex
        let saved = try await dbPool.write { db -> StoredMemory? in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM memories WHERE id = ?", arguments: [id])
                .map(Self.decodeMemory), row.metadata?.objectValue?["kind"] == .string("correction") else {
                throw MemoryV2Error.recordNotFound
            }
            guard try Self.recordCorrectionOccurrence(metadata: metadata, rowID: id, createdAt: row.createdAt, on: id, in: db) else { return nil }
            var incoming = row
            incoming.source = source
            incoming.metadata = metadata
            return try Self.foldDuplicate(dataRoot: self.dataRoot, incoming, into: row, in: db, tombstones: tombstones)
        }
        guard let saved else { return }
        await pokeProjectionHooks([saved])
    }

    /// A window starting before the ledger's complete coverage throws: an uncovered window is never read as fewer corrections.
    private static func requireCorrectionCoverage(from start: Date, in db: Database) throws {
        guard let since = try Double.fetchOne(db, sql: "SELECT complete_since FROM correction_ledger_state WHERE id = 1"),
              since.isFinite else {
            throw MemoryStorageError.databaseUnavailable("correction ledger coverage is unavailable")
        }
        guard start.timeIntervalSince1970 >= since else {
            throw MemoryStorageError.databaseUnavailable(
                """
                    Complete correction history is available only since \(Date(timeIntervalSince1970: since).ISO8601Format()); earlier duplicate previews \
                    discarded occurrences.
                    """)
        }
    }

    func correctionMoments(from start: Date, to end: Date) async throws -> [CorrectionMoment] {
        try await dbPool.read { db in
            try Self.requireCorrectionCoverage(from: start, in: db)
            return try Row.fetchAll(db, sql: """
                SELECT c.session_id AS correction_session, c.occurred_at AS correction_date
                FROM correction_occurrences c JOIN memories ON memories.id = c.memory_id
                WHERE c.occurred_at > ? AND c.occurred_at <= ? AND memories.status != 'deleted'
                ORDER BY c.occurred_at, c.memory_id, c.origin_id
                """, arguments: [start.timeIntervalSince1970, end.timeIntervalSince1970]).map { row in
                    let instant: Double = try row.decode(forColumn: "correction_date")
                    guard instant.isFinite else {
                        throw MemoryStorageError.invalidTemporalEvidence("correction occurrence time is not finite")
                    }
                    let session: String? = try row.decode(forColumn: "correction_session")
                    return CorrectionMoment(session: session, at: Date(timeIntervalSince1970: instant))
                }
        }
    }

    public func dreamCorrections(since: Date, through: Date) async throws
        -> (distinct: Int, occurrences: Int, examples: [(text: String, occurrences: Int)]) {
        let candidates: [(record: MemoryRecord, occurrences: Int)] = try await dbPool.read { db in
            try Self.requireCorrectionCoverage(from: since, in: db)
            let start = since.timeIntervalSince1970, end = through.timeIntervalSince1970
            let rows = try Row.fetchAll(db, sql: """
                WITH contributions(id, instant, occurrences) AS (
                    SELECT id, memory_trimmed_created_time(created_at) AS created, 0 FROM memories
                    WHERE status = 'active' AND created > ? AND created <= ?
                    UNION ALL
                    SELECT memory_id, MAX(occurred_at), COUNT(*) FROM correction_occurrences
                    WHERE occurred_at > ? AND occurred_at <= ? GROUP BY memory_id
                ), candidates AS (
                    SELECT id, MAX(instant) AS latest, SUM(occurrences) AS occurrences FROM contributions GROUP BY id
                )
                SELECT \(Self.memoryProjectionColumns), occurrences FROM candidates JOIN memories USING (id)
                WHERE status = 'active' ORDER BY latest DESC, id COLLATE memory_curation_order
                """, arguments: [start, end, start, end])
            return try rows.compactMap { row in
                let record = try MemoryRecord(stored: Self.decodeMemoryProjection(row))
                let speaker = record.evidence?.objectValue?["speaker"]?.stringValue
                guard MemoryLifecycle.isRecallEligible(record.lifecycle),
                      !Self.metadataFlag(record.extras, Self.pendingAdmissionKey),
                      speaker == CognitiveCare.ownerKey || speaker == "user",
                      MemoryRecallScoring.isCorrection(record, tags: record.tags ?? [])
                        || record.extras?.objectValue?[MemoryManagerLane.supersedesKey] != nil else { return nil }
                return (record, try row.decode(forColumn: "occurrences"))
            }
        }
        let trust = MemoryDataProvenance.reading(dataRoot: dataRoot, candidates.map { $0.record.extras })
        let eligible = candidates.filter { MemoryDataProvenance.sources(in: $0.record.extras, trust: trust).isEmpty }
        return (eligible.count, eligible.reduce(0) { $0 + $1.occurrences }, eligible.prefix(3).map { ($0.record.text, $0.occurrences) })
    }

    func correctionOccurrences(from start: Date, to end: Date) async throws -> [CorrectionOccurrence] {
        try await dbPool.read { db in
            try Self.requireCorrectionCoverage(from: start, in: db)
            return try Row.fetchAll(db, sql: """
                SELECT memories.*, c.origin_id AS correction_origin, c.at AS correction_at,
                       c.occurred_at AS correction_date, c.session_id AS correction_session,
                       c.history AS correction_history
                FROM correction_occurrences c JOIN memories ON memories.id = c.memory_id
                WHERE c.occurred_at >= ? AND c.occurred_at < ? AND memories.status != 'deleted'
                ORDER BY c.occurred_at DESC, c.memory_id, c.origin_id
                """, arguments: [start.timeIntervalSince1970, end.timeIntervalSince1970]).map { row in
                    let instant: Double = try row.decode(forColumn: "correction_date")
                    let at: String = try row.decode(forColumn: "correction_at")
                    guard instant.isFinite, NativeTimestampFormat.parseOptionalISO8601FractionalFirst(at)?.timeIntervalSince1970 == instant else {
                        throw MemoryStorageError.invalidTemporalEvidence("correction occurrence time disagrees with its timestamp")
                    }
                    return try CorrectionOccurrence(memory: Self.decodeMemory(row),
                        originID: row.decode(forColumn: "correction_origin"),
                        at: at, date: Date(timeIntervalSince1970: instant),
                        sessionID: row.decode(forColumn: "correction_session"), history: row.decode(forColumn: "correction_history"))
                }
        }
    }
}

extension SwiftNativeMemoryV2 {
    public static func correctionMoments(dataRoot: URL, since: Date, through: Date) async throws -> [CorrectionMoment] {
        try await resolvedStorage(dataRoot: dataRoot).correctionMoments(from: since, to: through)
    }

    func repeatCorrection(id: String, source: String, turnMetadata: [String: JSONValue], context: MemoryWriteContext) async throws {
        try await ensureCanonicalAttachment()
        guard let storage else { throw MemoryV2Error.storageUnavailable }
        var metadata = turnMetadata
        metadata["kind"] = .string("correction")
        try await storage.repeatCorrection(id: id, source: source, metadata: .object(metadata), context: context)
    }
}
