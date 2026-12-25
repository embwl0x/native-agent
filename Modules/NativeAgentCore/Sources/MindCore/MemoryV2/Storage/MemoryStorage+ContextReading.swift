import Foundation
import GRDB
import NativeAgentCore
// Blueprint: | `MemoryStorage+ContextReading.swift` | `MemoryContextReading`: the memories context is made from, all of them or those changed since a revision, read in one snapshot with the revision they are true of |

package struct MemoryContextReading: Sendable {
    package let revision: Int64
    package let ids: Set<String>?
    package let records: [StoredMemory]
    package let passages: [String: [MemoryPassage]]
}

extension MemoryStorage {
    package func contextReading(since revision: Int64?, also owed: Set<String> = []) async throws -> MemoryContextReading {
        try await dbPool.read { db in
            let current = try Self.recallGeneration(in: db)
            var ids: Set<String>?, scope = "", arguments: StatementArguments = []
            if let revision, revision <= current {
                let changed = try String.fetchAll(db, sql: "SELECT memory_id FROM memory_changes WHERE revision > ?", arguments: [revision])
                let touched = owed.union(changed.map(Self.contextRecordID))
                guard !touched.isEmpty else { return MemoryContextReading(revision: current, ids: [], records: [], passages: [:]) }
                ids = touched
                scope = " AND memory_context_id(id) IN (SELECT value FROM json_each(?))"
                arguments = [String(decoding: try JSONEncoder().encode(touched), as: UTF8.self)]
            }
            let records = try Row.fetchAll(db, sql: """
                SELECT * FROM memories WHERE status = 'active' AND lifecycle NOT IN \(MemoryLifecycle.recallExcludedSQL)\(scope)
                """, arguments: arguments).map(Self.decodeMemory)
            return MemoryContextReading(revision: current, ids: ids, records: records,
                                        passages: try Self.passages(ids: ids == nil ? nil : records.map(\.id), in: db))
        }
    }

    static func countChanges(in db: Database) throws {
        func changed(_ ids: String...) -> String {
            "UPDATE memory_metadata SET value = value + 1 WHERE key = 'recall_generation';" + ids.map { id in
                """

                INSERT INTO memory_changes (memory_id, revision)
                VALUES (\(id), (SELECT value FROM memory_metadata WHERE key = 'recall_generation'))
                ON CONFLICT(memory_id) DO UPDATE SET revision = excluded.revision;
                """
            }.joined()
        }
        try db.execute(sql: """
            CREATE TABLE memory_changes (memory_id TEXT PRIMARY KEY NOT NULL, revision INTEGER NOT NULL) WITHOUT ROWID;
            CREATE INDEX memory_changes_revision ON memory_changes(revision);
            DROP TRIGGER memory_recall_generation_insert;
            DROP TRIGGER memory_recall_generation_delete;
            DROP TRIGGER memory_recall_generation_update;
            DROP TRIGGER memory_passages_recall_insert;
            DROP TRIGGER memory_passages_recall_delete;
            CREATE TRIGGER memory_recall_generation_insert AFTER INSERT ON memories
            BEGIN
              \(changed("NEW.id"))
            END;
            CREATE TRIGGER memory_recall_generation_delete AFTER DELETE ON memories
            BEGIN
              \(changed("OLD.id"))
            END;
            CREATE TRIGGER memory_recall_generation_update
            AFTER UPDATE OF id, content, persona_id, source, confidence, created_at, updated_at,
              embedding, embedding_epoch, status, metadata_json, lifecycle,
              valid_from, valid_to, observed_at, evidence_json ON memories
            BEGIN
              \(changed("OLD.id", "NEW.id"))
            END;
            CREATE TRIGGER memory_passages_recall_insert AFTER INSERT ON memory_passages
            BEGIN
              \(changed("NEW.memory_id"))
            END;
            CREATE TRIGGER memory_passages_recall_delete AFTER DELETE ON memory_passages
            BEGIN
              \(changed("OLD.memory_id"))
            END;
            """)
    }
}
