import Foundation
import NativeAgentShared
import GRDB
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MemoryStorage+Tombstones.swift` | `MemoryStorage`: forget exact copies and refuse repeats, close rejections and owed vectors |

extension MemoryStorage {

    static let forgottenMemoryReason = "deleted_memory"
    static let forgottenMemorySQL = "reason = '\(forgottenMemoryReason)'"

    package struct Forgotten {
        fileprivate let ids: Set<String>
        fileprivate let tombstones: [Row]
        fileprivate let owners: [String: UUID]
    }

    static func openCopy(at path: URL) throws -> DatabaseQueue {
        let queue = try DatabaseQueue(path: path.path, configuration: Self.databaseConfiguration())
        guard try queue.writeWithoutTransaction({ try String.fetchOne($0, sql: "PRAGMA journal_mode = DELETE") }) == "delete" else {
            throw MemoryStorageError.databaseUnavailable("The memory copy could not leave SQLite WAL mode")
        }
        try Self.migrator.migrate(queue)
        return queue
    }

    package static func forgotten(at path: URL) throws -> Forgotten {
        var configuration = Self.databaseConfiguration()
        configuration.readonly = true
        let source = try DatabaseQueue(path: path.path, configuration: configuration)
        let forgotten = try source.read { db in
            Forgotten(ids: try Set(String.fetchAll(db, sql: "SELECT record_id FROM forgotten_memory_ids")),
                tombstones: try Row.fetchAll(db, sql: "SELECT * FROM tombstones WHERE \(Self.forgottenMemorySQL)"),
                owners: try Self.presentationOwners(db))
        }
        try source.close()
        return forgotten
    }

    package static func keepForgotten(_ forgotten: Forgotten, in path: URL) throws {
        let destination = try openCopy(at: path)
        try destination.write { db in
            let restored = try Self.presentationOwners(db)
            for (key, owner) in forgotten.owners {
                let current = PresentationChoice.owner(of: key, in: restored)
                guard current != owner, forgotten.ids.contains(PresentationMemory.id(for: current)) else { continue }
                try Self.replacePresentationOwner(key, with: owner, in: db)
            }
            let epoch = try Self.embeddingEpochState(in: db).activeEpoch
            for id in forgotten.ids {
                try db.execute(sql: "INSERT INTO forgotten_memory_ids VALUES (?) ON CONFLICT(record_id) DO NOTHING", arguments: [id])
            }
            for row in forgotten.tombstones {
                let vector = try Self.decodeEmbedding(row.decode(forColumn: "embedding"))
                let vectorEpoch: String? = try row.decode(forColumn: "embedding_epoch")
                let compatible = vector != nil && vectorEpoch == epoch
                let words: String = try row.hasColumn("words_hash") ? row.decode(forColumn: "words_hash")
                    : Self.canonicalHash(row.decode(forColumn: "content"))
                try Self.upsertTombstone(db: db, hash: row.decode(forColumn: "content_hash"), words: words,
                    content: "", reason: Self.forgottenMemoryReason,
                    embedding: compatible ? vector : nil, embeddingEpoch: compatible ? vectorEpoch : nil,
                    rejectedAt: row.decode(forColumn: "rejected_at"))
            }
            try db.execute(sql: """
                INSERT OR IGNORE INTO forgotten_memory_ids (record_id)
                SELECT memory_context_id(id) FROM memories
                WHERE \(Self.exactTombstoneSQL(content: "memories.content", matching: Self.forgottenMemorySQL));
                DELETE FROM memories WHERE memory_context_id(id) IN (SELECT record_id FROM forgotten_memory_ids);
                """)
            try Self.removeForgottenProposals(in: db)
            try Self.requireSemanticIntegrity(in: db)
        }
        try destination.close()
    }

    nonisolated func forgottenMemoryIDs(matching ids: Set<String>) throws -> Set<String> {
        guard !ids.isEmpty else { return [] }
        let keys = String(decoding: try JSONEncoder().encode(ids.map(Self.contextRecordID)), as: UTF8.self)
        return try dbPool.read { db in
            try Set(String.fetchAll(db, sql: """
                SELECT record_id FROM forgotten_memory_ids WHERE record_id IN (SELECT value FROM json_each(?))
                """, arguments: [keys]))
        }
    }

    static func removeForgottenProposals(in db: Database) throws {
        try db.execute(sql: """
            DELETE FROM proposals WHERE memory_tombstone_hash(content) IN
                (SELECT content_hash FROM tombstones WHERE \(forgottenMemorySQL))
            """)
    }

    static func upsertTombstone(
        db: Database, hash: String, words: String, content: String, reason: String?,
        embedding: [Float]?, embeddingEpoch: String?,
        rejectedAt: String = NativeTimestampFormat.fractionalZulu(Date())
    ) throws {
        try db.execute(sql: """
            INSERT INTO tombstones (content_hash, words_hash, content, rejected_at, reason, embedding, embedding_epoch)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(content_hash) DO UPDATE SET
              words_hash = excluded.words_hash, content = excluded.content, rejected_at = excluded.rejected_at, reason = excluded.reason,
              embedding = COALESCE(excluded.embedding, tombstones.embedding),
              embedding_epoch = COALESCE(excluded.embedding_epoch, tombstones.embedding_epoch)
            WHERE tombstones.reason IS NOT ? OR excluded.reason IS ?
            """, arguments: [hash, words, content, rejectedAt, reason, encodeEmbedding(embedding), embeddingEpoch,
                             forgottenMemoryReason, forgottenMemoryReason])
    }

    public func repeatsTombstone(content: String) async throws -> Bool {
        try await dbPool.read { db in
            try Self.repeatsTombstone(content: content, in: db)
        }
    }

    static func repeatsTombstone(content: String, in db: Database) throws -> Bool {
        try Bool.fetchOne(db, sql: "SELECT \(repeatTombstoneSQL(content: ":content"))", arguments: ["content": content]) == true
    }

    static func repeatTombstoneSQL(content: String) -> String {
        "EXISTS (SELECT 1 FROM tombstones WHERE content_hash = memory_tombstone_hash(\(content)) OR words_hash = canonical_hash(\(content)))"
    }

    static func exactTombstoneSQL(content: String, matching predicate: String = "1") -> String {
        "EXISTS (SELECT 1 FROM tombstones WHERE content_hash = memory_tombstone_hash(\(content)) AND (\(predicate)))"
    }

    func tombstonesOwingVectors(limit: Int) async throws -> [(hash: String, content: String)] {
        try await dbPool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT content_hash, content FROM tombstones
                WHERE embedding IS NULL AND TRIM(COALESCE(content, '')) <> ''
                ORDER BY rowid LIMIT ?
                """, arguments: [max(1, limit)]).map { row -> (hash: String, content: String) in
                    (try row.decode(forColumn: "content_hash"), try row.decode(forColumn: "content"))
                }
        }
    }

    func landOwedTombstoneVector(hash: String, content: String, vector: [Float], epoch: MemoryEmbeddingEpoch) async throws -> Bool {
        try await dbPool.write { db in
            try Self.requireWritableEpoch(in: db, vector: vector, epoch: epoch.rawValue)
            try db.execute(sql: """
                UPDATE tombstones SET embedding = ?, embedding_epoch = ?
                WHERE content_hash = ? AND content = ? AND embedding IS NULL
                """, arguments: [Self.encodeEmbedding(vector), epoch.rawValue, hash, content])
            return db.changesCount > 0
        }
    }

    static func requireNotTombstoned(_ memory: StoredMemory, in db: Database) throws {
        if try repeatsTombstone(content: memory.content, in: db) { throw MemoryStorageError.tombstoned(memory.id) }
    }

    package static let closeRejectionKey = "close_rejection"

    static func closeRejection(to vector: [Float]?, epoch: String?, in db: Database) throws -> String? {
        guard let vector, let epoch else { return nil }
        let cosine = VectorMath.CosineQuery(vector)
        let rows = try Row.fetchCursor(db, sql: """
            SELECT content, embedding, (\(forgottenMemorySQL)) IS 1 AS forgotten FROM tombstones WHERE embedding_epoch = ?
            """, arguments: [epoch])
        var nearest: (words: String, forgotten: Bool, cosine: Double)?
        while let row = try rows.next() {
            let score = cosine.score(try decodeEmbedding(row.decode(forColumn: "embedding")))
            if let nearest, score <= nearest.cosine { continue }
            nearest = (try row.decode(forColumn: "content"), try row.decode(forColumn: "forgotten"), score)
        }
        guard let nearest, nearest.cosine >= memoryNearVerbatimSimilarity else { return nil }
        return nearest.forgotten ? "You asked me to forget something close to this." : "You turned down something close to this: \(nearest.words)"
    }
}
