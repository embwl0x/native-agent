import CryptoKit
import Foundation
import GRDB
import PersistenceCore
// Blueprint: | `ContextSQLiteStore+Maintenance.swift` | `ContextSQLiteStore`: feedback, health, pruning and vacuum |

struct ContextStoredFeedbackEvent: Sendable {
    let ordinal: Int64
    let event: ContextFeedbackEvent
}

typealias ContextStoredFeedback = (events: [ContextStoredFeedbackEvent], ordinal: Int64)

extension ContextSQLiteStore {
    public func markSourceDegraded(
        _ sourceID: ContextSourceID,
        error: String
    ) async throws {
        try await dbPool.write { db in try Self.markDegraded(sourceID, error: error, in: db) }
    }

    static func markDegraded(_ sourceID: ContextSourceID, error: String, in db: Database) throws {
        let boundedError = bounded(error, maxUTF8Bytes: 2_048, fallback: "compile failed")
        try db.execute(
            sql: """
            UPDATE context_sources
            SET health = 'degraded'
            WHERE id = ? AND health != 'removed'
            """,
            arguments: [sourceID.rawValue]
        )
        try db.execute(
            sql: """
            UPDATE context_source_versions
            SET health = 'degraded', last_error = ?
            WHERE source_id = ? AND valid_to_generation IS NULL AND health != 'removed'
            """,
            arguments: [boundedError, sourceID.rawValue]
        )
    }

    func recordFeedbackEvents(_ makeEvents: @Sendable (Int64) -> [ContextFeedbackEvent]) async throws -> [ContextStoredFeedbackEvent] {
        try await dbPool.write { db in
            let previous = try Self.feedbackOrdinal(in: db)
            guard previous < Int64.max - 1 else {
                throw ContextFlowStoreError.malformedStoredValue("context feedback ordinal exhausted")
            }
            let events = makeEvents(previous + 1)
            for event in events {
                if try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM context_feedback_events WHERE id = ?)", arguments: [event.id]) == true {
                    return []
                }
            }
            var saved: [ContextStoredFeedbackEvent] = []
            for (place, event) in events.enumerated() {
                let ordinal = previous + 1 + Int64(place)
                try db.execute(
                    sql: """
                    INSERT INTO context_feedback_events (
                        sequence, id, atom_ids_json, signal_json, time_bucket, evidence_ids_json, created_at
                    ) VALUES (?, ?, ?, ?, ?, ?, ?)
                    """,
                    arguments: [
                        ordinal,
                        event.id,
                        try Self.encodeJSON(event.atomIDs),
                        try Self.encodeJSON(event.signal),
                        event.timeBucket,
                        try Self.encodeJSON(event.evidenceIDs),
                        event.at.timeIntervalSince1970,
                    ]
                )
                saved.append(ContextStoredFeedbackEvent(ordinal: ordinal, event: event))
            }
            try db.execute(sql: """
                DELETE FROM context_feedback_events
                WHERE sequence < COALESCE((
                    SELECT sequence FROM context_feedback_events
                    ORDER BY sequence DESC
                    LIMIT 1 OFFSET 4095
                ), 0)
                """)
            return saved
        }
    }

    func retainedFeedback() async throws -> ContextStoredFeedback {
        try await dbPool.write { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT sequence, id, atom_ids_json, signal_json, time_bucket, evidence_ids_json, created_at
                FROM context_feedback_events
                ORDER BY sequence DESC
                LIMIT 4096
                """
            )
            let events = try rows.reversed().compactMap { row in
                try Self.decodeFeedbackEvent(row).map { ContextStoredFeedbackEvent(ordinal: row["sequence"], event: $0) }
            }
            return (events, try Self.feedbackOrdinal(in: db))
        }
    }

    private static func feedbackOrdinal(in db: Database) throws -> Int64 {
        guard let ordinal = try Int64.fetchOne(db, sql: """
            SELECT MAX(
                0,
                COALESCE((SELECT MAX(seq) FROM sqlite_sequence WHERE name = 'context_feedback_events'), 0),
                COALESCE((SELECT MAX(sequence) FROM context_feedback_events), 0)
            )
            """) else {
            throw ContextFlowStoreError.malformedStoredValue("context feedback ordinal unavailable")
        }
        return ordinal
    }

    func degradedSourceIDs() async throws -> Set<ContextSourceID> {
        try await dbPool.read { db in
            Set(try String.fetchAll(db, sql: "SELECT id FROM context_sources WHERE health = 'degraded'")
                .map(ContextSourceID.init(rawValue:)))
        }
    }

    public func healthSnapshot() async throws -> ContextStoreHealthSnapshot {
        try await dbPool.read { db in
            let activeGenerationID = try Int64.fetchOne(
                db,
                sql: "SELECT id FROM context_generations WHERE status = 'completed' ORDER BY id DESC LIMIT 1"
            )
            let degraded = try Self.countSources(health: .degraded, db: db)
            return ContextStoreHealthSnapshot(activeGenerationID: activeGenerationID, degradedSources: degraded)
        }
    }

    public func prune() async throws -> ContextStorePruneResult {
        try await dbPool.write { db in
            let latest = try Int64.fetchAll(
                db,
                sql: """
                SELECT id FROM context_generations
                WHERE status = 'completed'
                ORDER BY id DESC LIMIT ?
                """,
                arguments: [8]
            )
            let kept = Set(latest).sorted()
            let keptRows = kept.isEmpty ? "SELECT NULL WHERE 0" : "VALUES " + kept.map { _ in "(?)" }.joined(separator: ",")
            let arguments = StatementArguments(kept)
            let deletedVersions = try [
                "context_atom_versions", "context_source_versions"
            ].map { table in
                try db.execute(
                    sql: """
                    WITH kept(id) AS (\(keptRows))
                    DELETE FROM \(table)
                    WHERE NOT EXISTS (
                        SELECT 1 FROM kept
                        WHERE id >= valid_from_generation
                          AND (valid_to_generation IS NULL OR id <= valid_to_generation)
                    )
                    """,
                    arguments: arguments
                )
                return db.changesCount
            }
            try db.execute(
                sql: """
                WITH kept(id) AS (\(keptRows))
                DELETE FROM context_generations
                WHERE status = 'completed' AND id NOT IN (SELECT id FROM kept)
                """,
                arguments: arguments
            )
            let deletedGenerations = db.changesCount

            try db.execute(sql: """
                DELETE FROM context_sources
                WHERE health = 'removed'
                  AND NOT EXISTS (
                    SELECT 1 FROM context_source_versions
                    WHERE context_source_versions.source_id = context_sources.id
                  )
                """)

            return ContextStorePruneResult(
                deletedGenerations: deletedGenerations,
                deletedAtomVersions: deletedVersions[0],
                deletedSourceVersions: deletedVersions[1]
            )
        }
    }

    public func vacuum() async throws {
        try await dbPool.writeWithoutTransaction { db in
            try db.execute(sql: "VACUUM")
        }
    }

    private static func countSources(health: ContextSourceHealth, db: Database) throws -> Int {
        try Int.fetchOne(
            db,
            sql: "SELECT COUNT(*) FROM context_sources WHERE health = ?",
            arguments: [health.rawValue]
        ) ?? 0
    }
}
