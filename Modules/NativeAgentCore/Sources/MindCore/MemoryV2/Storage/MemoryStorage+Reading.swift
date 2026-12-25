import Foundation
import GRDB
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MemoryStorage+Reading.swift` | What one memory touches and how it was corrected: its graph neighbours, its recorded correction occurrences, the proposals waiting to replace it, the memories it replaced and where its own replacements end, and the note of a correction the user sent about it |

public struct MemoryTie: Sendable, Equatable {
    public let entity: String
    public let name: String
    public let kind: String
    public let relation: String
}

public struct MemoryCorrectionSent: Sendable, Equatable {
    public static let key = "correction_sent"
    public let session: String
    public let message: String
    public let at: String
    public let words: String

    public init(session: String, message: String, at: String, words: String) {
        self.session = session
        self.message = message
        self.at = at
        self.words = words
    }

    public init?(in metadata: JSONValue?) {
        guard let fields = metadata?.objectValue?[Self.key]?.objectValue, let session = fields["session_id"]?.stringValue,
              let message = fields["message_id"]?.stringValue, let at = fields["at"]?.stringValue,
              let words = fields["content_hash"]?.stringValue else { return nil }
        self.init(session: session, message: message, at: at, words: words)
    }

    var json: JSONValue {
        .object(["session_id": .string(session), "message_id": .string(message), "at": .string(at), "content_hash": .string(words)])
    }
}

extension MemoryStorage {
    public func ties(of id: String) async throws -> [MemoryTie] {
        try await dbPool.read { db in
            try Row.fetchAll(db, sql: """
                WITH fact AS (SELECT id FROM kg_entities WHERE type = 'fact' AND json_extract(metadata_json, '$.memory_id') = ?)
                SELECT e.id AS id, e.name AS name, e.type AS kind, r.type AS relation
                FROM kg_relationships r
                JOIN kg_entities e ON e.id = CASE WHEN r.from_id IN fact THEN r.to_id ELSE r.from_id END
                WHERE (r.from_id IN fact OR r.to_id IN fact) AND e.id NOT IN fact
                ORDER BY e.type = 'fact', COALESCE(e.mention_count, 0) DESC, e.name
                """, arguments: [id]).map { row in
                    let name: String? = try row.decode(forColumn: "name")
                    let kind: String? = try row.decode(forColumn: "kind")
                    return try MemoryTie(entity: row.decode(forColumn: "id"), name: name ?? "", kind: kind ?? "",
                                         relation: row.decode(forColumn: "relation"))
                }
        }
    }

    public func corrections(of id: String) async throws -> [(at: String, session: String?, history: String?)] {
        try await dbPool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT at, session_id, history FROM correction_occurrences WHERE memory_id = ? ORDER BY occurred_at
                """, arguments: [id]).map { row in
                    (at: try row.decode(forColumn: "at"), session: try row.decode(forColumn: "session_id"),
                     history: try row.decode(forColumn: "history"))
                }
        }
    }

    public func proposals(replacing id: String) async throws -> [StoredProposal] {
        try await dbPool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT * FROM proposals WHERE status = 'pending' AND \(Self.visibleProposalSQL)
                  AND json_extract(metadata_json, '$.supersedes_memory_id') = ? ORDER BY staged_at DESC
                """, arguments: [id]).map(Self.decodeProposal)
                .filter { MemoryStore.awaitsReview(content: $0.content, metadata: $0.metadata) }
        }
    }

    public func replaced(by id: String) async throws -> [StoredMemory] {
        try await dbPool.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM memories WHERE \(MemoryReplacement.sql) = ? ORDER BY updated_at DESC",
                             arguments: [id]).map(Self.decodeMemory)
        }
    }

    public func replacement(of memory: StoredMemory) async throws -> MemoryReplacement? {
        guard let first = MemoryReplacement.id(in: memory.metadata) else { return nil }
        return try await dbPool.read { db -> MemoryReplacement? in
            var next = first, seen: Set<String> = [memory.id]
            while seen.insert(next).inserted {
                guard let record = try Row.fetchOne(db, sql: "SELECT * FROM memories WHERE id = ?", arguments: [next]).map(Self.decodeMemory),
                      MemoryLifecycle.normalized(record.lifecycle) != MemoryLifecycle.deleted else { return .gone }
                if record.isHeld() { return .held(record) }
                guard let further = MemoryReplacement.id(in: record.metadata) else { return .past }
                next = further
            }
            return .past
        }
    }

    public func noteCorrection(_ sent: MemoryCorrectionSent, on id: String) async throws {
        try await dbPool.write { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM memories WHERE id = ?", arguments: [id]).map(Self.decodeMemory) else {
                throw MemoryV2Error.recordNotFound
            }
            var fields = row.metadata?.objectValue ?? [:]
            fields[MemoryCorrectionSent.key] = sent.json
            try db.execute(sql: "UPDATE memories SET metadata_json = ? WHERE id = ?",
                           arguments: [Self.encodeMetadata(.object(fields)), id])
        }
        invalidateRecallCache()
    }
}
