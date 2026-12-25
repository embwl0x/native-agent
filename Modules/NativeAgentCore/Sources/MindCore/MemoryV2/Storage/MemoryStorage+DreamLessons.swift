import Foundation
import GRDB
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MemoryStorage+DreamLessons.swift` | The memory each lesson of an unfinished dream lives in, its own row or the one it folded into, written with it and kept until that dream's journal is done; what it replaced, and every lesson ever written with the line it came from |

extension MemoryStorage {
    package static let dreamLessonKey = "dream_lesson"

    package struct DreamLessonRow: Sendable {
        package let memory: StoredMemory
        package let replaced: Set<String>
    }

    static func settleDreamLesson(_ metadata: JSONValue?, on id: String, in db: Database) throws {
        guard let key = metadata?.objectValue?[dreamLessonKey]?.stringValue else { return }
        try db.execute(sql: """
            INSERT INTO dream_lessons (key, memory_id) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET memory_id = excluded.memory_id
            """, arguments: [key, id])
    }

    package func dreamLesson(_ key: String) async throws -> DreamLessonRow? {
        try await dbPool.read { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT m.* FROM dream_lessons l JOIN memories m ON m.id = l.memory_id WHERE l.key = ?
                """, arguments: [key]).map(Self.decodeMemory) else { return nil }
            let replaced = try String.fetchAll(db, sql: """
                SELECT id FROM memories WHERE json_extract(metadata_json, '$.superseded_by') = ?
                """, arguments: [row.id])
            return DreamLessonRow(memory: row, replaced: Set(replaced))
        }
    }

    package func dreamLessonsWritten() async throws -> [(id: String, text: String, current: Bool, at: Date, from: String)] {
        try await dbPool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, content, status = 'active' AND coalesce(lifecycle, '') NOT IN \(MemoryLifecycle.recallExcludedSQL) AS current,
                       memory_created_time(created_at) AS born, json_extract(metadata_json, '$.evidence.words') AS origin
                FROM memories WHERE json_valid(metadata_json) AND json_type(metadata_json, '$.lesson_kind') = 'text'
                """).compactMap { row in
                guard let born: Double = row["born"], let from: String = row["origin"] else { return nil }
                return (id: row["id"], text: row["content"], current: row["current"] ?? false, at: Date(timeIntervalSince1970: born), from: from)
            }
        }
    }

    package func keepDreamLessons(of dreams: Set<UUID>) async throws {
        let kept = String(decoding: try JSONEncoder().encode(dreams), as: UTF8.self)
        try await dbPool.write { db in
            try db.execute(sql: "DELETE FROM dream_lessons WHERE substr(key, 1, 36) NOT IN (SELECT value FROM json_each(?))", arguments: [kept])
        }
    }
}
