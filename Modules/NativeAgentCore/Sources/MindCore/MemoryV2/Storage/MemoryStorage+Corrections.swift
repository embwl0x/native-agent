import Foundation
import NativeAgentShared
import GRDB
import PersistenceCore
// Blueprint: | `MemoryStorage+Corrections.swift` | `MemoryStorage`, `correctionMoments`: idempotent canonical correction occurrences; reviewed agreements and challenged results |

public struct CorrectionMoment: Sendable, Equatable {
    public let session: String?
    public let at: Date
    package let target: CorrectionTarget?
}

extension MemoryStorage {
    @discardableResult
    static func recordCorrectionOccurrence(metadata: JSONValue?, rowID: String, createdAt: String, on id: String,
                                           proposal: Bool = false, review: CorrectionReview? = nil, in db: Database) throws -> Bool {
        guard case .object(let metadata)? = metadata, metadata["kind"] == .string("correction") else { return false }
        let at: String
        if let supplied = metadata["turn_at"] {
            guard case .string(let value) = supplied else {
                throw MemoryStorageError.invalidTemporalEvidence("correction turn_at must be an ISO-8601 timestamp")
            }
            at = value
        } else {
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
        let table = proposal ? "correction_proposal_occurrences" : "correction_occurrences"
        let owner = proposal ? "proposal_id" : "memory_id"
        let details = try review.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        if let prior = try Row.fetchOne(db, sql: """
            SELECT occurred_at, session_id, history, review FROM \(table)
            WHERE \(owner) = ? AND origin_id = ?
            """, arguments: [id, origin]) {
            let priorDate: Double = try prior.decode(forColumn: "occurred_at")
            let priorSession: String? = try prior.decode(forColumn: "session_id")
            let priorHistory: String? = try prior.decode(forColumn: "history")
            guard priorDate == date.timeIntervalSince1970, priorSession == session, priorHistory == history else {
                throw MemoryStorageError.invalidTemporalEvidence("correction origin already has different occurrence evidence")
            }
            let saved: String? = try prior.decode(forColumn: "review")
            guard saved == nil, let details else { return false }
            try db.execute(sql: "UPDATE \(table) SET review = ? WHERE \(owner) = ? AND origin_id = ?",
                           arguments: [details, id, origin])
            return true
        }
        try db.execute(sql: """
            INSERT INTO \(table) (\(owner), origin_id, at, occurred_at, session_id, history, review)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """, arguments: [id, origin, at, date.timeIntervalSince1970, session, history, details])
        return true
    }

    static func recordProposedCorrection(_ proposal: StoredProposal, on id: String, review: CorrectionReview? = nil, in db: Database) throws {
        try recordCorrectionOccurrence(metadata: proposal.metadata, rowID: proposal.id, createdAt: proposal.stagedAt,
                                       on: id, proposal: true, review: review, in: db)
    }

    func repeatCorrection(_ target: MemoryManagerReviewedTarget, kind: String, surface: String, metadata: JSONValue,
                          review: CorrectionReview) async throws -> Bool {
        try await dbPool.write { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM memories WHERE id = ?", arguments: [target.id]).map(Self.decodeMemory),
                  !target.pending, row.isHeld(), !row.isReplaced, !Self.metadataFlag(row.metadata, Self.pendingAdmissionKey),
                  MemoryKindStamp.agreementKinds.contains(kind), MemoryKindStamp.kind(of: row.metadata) == kind,
                  MemoryManagerLane.contentFingerprint(row.content) == target.fingerprint,
                  MemoryRecordDisclosurePolicy.classify(MemoryRecord(stored: row))?.permits(surface: surface, personaID: nil) == true,
                  let raw = metadata.objectValue?["turn_at"]?.stringValue, let at = MemoryRecallScoring.parseTimestamp(raw),
                  let created = MemoryRecallScoring.parseTimestamp(row.createdAt), created <= at,
                  MemoryRecallScoring.hasStarted(validFrom: row.validFrom, at: at) else { return false }
            if var fields = metadata.objectValue, fields[MemoryLimit.key] != nil {
                let held = row.metadata?.objectValue ?? [:]
                MemoryLimit.carry(from: held, into: &fields)
                guard fields[MemoryLimit.key] == (held[MemoryLimit.key] ?? .null) else { return false }
            }
            return try Self.recordCorrectionOccurrence(metadata: metadata, rowID: row.id, createdAt: row.createdAt,
                                                       on: row.id, review: review, in: db)
        }
    }

    package func challenges() async throws -> [String: Date] {
        try await dbPool.read { db in
            var after: [String: Date] = [:]
            let rows = try Row.fetchCursor(db, sql: """
                SELECT json_extract(review, '$.target.result') AS result, MAX(occurred_at) AS corrected
                FROM correction_occurrences c JOIN memories m ON m.id = c.memory_id
                WHERE review IS NOT NULL AND m.status != 'deleted' AND json_extract(review, '$.target.action') IS NOT NULL
                GROUP BY json_extract(review, '$.target.result')
                """)
            while let row = try rows.next() {
                let result: String = try row.decode(forColumn: "result")
                let at: Double = try row.decode(forColumn: "corrected")
                after[result] = Date(timeIntervalSince1970: at)
            }
            return after
        }
    }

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
                SELECT c.session_id AS correction_session, c.occurred_at AS correction_date, c.review
                FROM correction_occurrences c JOIN memories ON memories.id = c.memory_id
                WHERE c.occurred_at > ? AND c.occurred_at <= ? AND memories.status != 'deleted'
                ORDER BY c.occurred_at, c.memory_id, c.origin_id
                """, arguments: [start.timeIntervalSince1970, end.timeIntervalSince1970]).map { row in
                    let instant: Double = try row.decode(forColumn: "correction_date")
                    guard instant.isFinite else {
                        throw MemoryStorageError.invalidTemporalEvidence("correction occurrence time is not finite")
                    }
                    let session: String? = try row.decode(forColumn: "correction_session")
                    let details: String? = try row.decode(forColumn: "review")
                    let review = try details.map { try JSONDecoder().decode(CorrectionReview.self, from: Data($0.utf8)) }
                    return CorrectionMoment(session: session, at: Date(timeIntervalSince1970: instant), target: review?.target)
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
                let count: Int = try row.decode(forColumn: "occurrences")
                guard speaker == CognitiveCare.ownerKey || speaker == "user",
                      count > 0 || MemoryRecallScoring.isCorrection(record, tags: record.tags ?? [])
                        || record.extras?.objectValue?[MemoryManagerLane.supersedesKey] != nil else { return nil }
                return (record, count)
            }
        }
        let trust = MemoryDataProvenance.reading(dataRoot: dataRoot, candidates.map { $0.record.extras })
        let eligible = candidates.filter { $0.record.mayDream(trust: trust) }
        return (eligible.count, eligible.reduce(0) { $0 + $1.occurrences }, eligible.prefix(3).map { ($0.record.wording, $0.occurrences) })
    }

    func correctionLessons(from start: Date, to end: Date, weeks: Set<String>, surface: String?) async throws -> [MemoryMissLesson] {
        try await dbPool.read { db in
            try Self.requireCorrectionCoverage(from: start, in: db)
            let rows = try Row.fetchCursor(db, sql: """
                SELECT \(Self.memoryProjectionColumns), c.origin_id AS correction_origin, c.at AS correction_at,
                       c.occurred_at AS correction_date, c.session_id AS correction_session,
                       c.history AS correction_history
                FROM correction_occurrences c JOIN memories ON memories.id = c.memory_id
                WHERE c.occurred_at >= ? AND c.occurred_at < ? AND memories.status != 'deleted'
                ORDER BY c.occurred_at DESC, c.memory_id, c.origin_id
                """, arguments: [start.timeIntervalSince1970, end.timeIntervalSince1970])
            var lessons: [MemoryMissLesson] = [], indices: [String: Int] = [:]
            while let row = try rows.next() {
                let instant: Double = try row.decode(forColumn: "correction_date")
                let at: String = try row.decode(forColumn: "correction_at")
                guard instant.isFinite, NativeTimestampFormat.parseOptionalISO8601FractionalFirst(at)?.timeIntervalSince1970 == instant else {
                    throw MemoryStorageError.invalidTemporalEvidence("correction occurrence time disagrees with its timestamp")
                }
                let memory = try Self.decodeMemoryProjection(row)
                let origin: String = try row.decode(forColumn: "correction_origin")
                let session: String? = try row.decode(forColumn: "correction_session")
                let history: String? = try row.decode(forColumn: "correction_history")
                let week = MemoryRecoveryReadout.isoWeek(Date(timeIntervalSince1970: instant))
                guard weeks.contains(week) else { continue }
                let record = MemoryRecord(stored: memory)
                let shown = surface == nil || MemoryRecordDisclosurePolicy.classify(
                    personaID: record.personaId, status: "active", lifecycle: nil, tags: record.tags, metadata: record.extras
                )?.permits(surface: surface, personaID: nil) == true
                let name = !shown ? "not shown on this surface" : memory.metadata?.objectValue?["lesson"]?.stringValue
                    ?? MemoryRecoveryReadout.lesson(metadata: memory.metadata, text: memory.content)
                let index = indices[name] ?? lessons.count
                if index == lessons.count {
                    indices[name] = index
                    lessons.append(MemoryMissLesson(lesson: name, countsByWeek: [:], misses: []))
                }
                lessons[index].countsByWeek[week, default: 0] += 1
                if lessons[index].misses.count < 10 {
                    lessons[index].misses.append(MemoryMiss(originId: origin, memoryId: memory.id, text: shown ? memory.wording : "",
                        at: at, week: week, sessionId: session, history: history))
                }
            }
            return lessons
        }
    }
}

extension MemoryStore {
    public static func correctionMoments(dataRoot: URL, since: Date, through: Date) async throws -> [CorrectionMoment] {
        try await resolvedStorage(dataRoot: dataRoot).correctionMoments(from: since, to: through)
    }

    func repeatCorrection(_ target: MemoryManagerReviewedTarget, kind: String, surface: String,
                          turnMetadata: [String: JSONValue], review: CorrectionReview, context: MemoryWriteContext) async throws -> Bool {
        try await ensureCanonicalAttachment()
        guard let storage else { throw MemoryV2Error.storageUnavailable }
        guard MemoryDataProvenance.steering(context.through, dataRoot: storage.dataRoot).isEmpty else { return false }
        var metadata = turnMetadata
        metadata["kind"] = .string("correction")
        return try await storage.repeatCorrection(target, kind: kind, surface: surface, metadata: .object(metadata), review: review)
    }
}
