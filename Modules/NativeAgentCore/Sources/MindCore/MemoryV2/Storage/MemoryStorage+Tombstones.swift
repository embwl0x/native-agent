import Foundation
import NativeAgentShared
import GRDB
import HashTreeCollections
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MemoryStorage+Tombstones.swift` | `MemoryStorage`: exact/semantic suppression and owed vectors |

extension MemoryStorage {

    static let forgottenMemoryReason = "deleted_memory"
    static let forgottenMemorySQL = "reason = '\(forgottenMemoryReason)'"

    package static func prepareRestoreEvidence(safety: (String) throws -> Data?, target: (String) throws -> Data?) throws -> Data? {
        for suffix in ["-wal", "-shm", "-journal"] {
            let path = Self.databaseRelativePath + suffix
            guard try safety(path) == nil, try target(path) == nil else {
                throw MemoryStorageError.databaseUnavailable("Unexpected SQLite sidecar in the restore image: \(path)")
            }
        }
        guard let safetyBytes = try safety(Self.databaseRelativePath) else { return nil }
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("NativeAgent-memory-restore-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer {
            do { try fm.removeItem(at: scratch) }
            catch { nativeLog("[memory-restore] staging cleanup unavailable: %@", error.localizedDescription) }
        }
        func open(_ path: URL, bytes: Data?) throws -> DatabaseQueue {
            try bytes?.write(to: path)
            let queue = try DatabaseQueue(path: path.path, configuration: Self.databaseConfiguration())
            guard try queue.writeWithoutTransaction({ try String.fetchOne($0, sql: "PRAGMA journal_mode = DELETE") }) == "delete" else {
                throw MemoryStorageError.databaseUnavailable("The restore image could not leave SQLite WAL mode")
            }
            try Self.migrator.migrate(queue)
            return queue
        }
        let source = try open(scratch.appendingPathComponent("safety.sqlite"), bytes: safetyBytes)
        let (ids, tombstones, owners) = try source.read { db in
            let ids = try String.fetchAll(db, sql: "SELECT record_id FROM forgotten_memory_ids")
            let rows = try Row.fetchAll(db, sql: "SELECT content, rejected_at, reason, embedding, embedding_epoch FROM tombstones")
            return (ids, rows, try Self.presentationOwners(db))
        }
        try source.close()
        guard !ids.isEmpty || !tombstones.isEmpty || !owners.isEmpty else { return nil }
        let image = scratch.appendingPathComponent("target.sqlite")
        let destination = try open(image, bytes: target(Self.databaseRelativePath))
        try destination.write { db in
            let restored = try Self.presentationOwners(db)
            for (key, owner) in owners where restored[key] != owner {
                try Self.replacePresentationOwner(key, with: owner, in: db)
            }
            let epoch = try Self.embeddingEpochState(in: db).activeEpoch
            for id in ids {
                try db.execute(sql: "INSERT INTO forgotten_memory_ids VALUES (?) ON CONFLICT(record_id) DO NOTHING", arguments: [id])
            }
            for row in tombstones {
                let vector = try Self.decodeEmbedding(row.decode(forColumn: "embedding"))
                let vectorEpoch: String? = try row.decode(forColumn: "embedding_epoch")
                let compatible = vector != nil && vectorEpoch == epoch
                try Self.upsertTombstone(db: db, content: row.decode(forColumn: "content"), reason: row.decode(forColumn: "reason"),
                    embedding: compatible ? vector : nil, embeddingEpoch: compatible ? vectorEpoch : nil,
                    rejectedAt: row.decode(forColumn: "rejected_at"))
            }
            try db.execute(sql: """
                DELETE FROM memories WHERE memory_context_id(id) IN (SELECT record_id FROM forgotten_memory_ids)
                OR \(Self.tombstoneExistsSQL(hash: "memory_tombstone_hash(memories.content)", matching: Self.forgottenMemorySQL))
                """)
            try Self.requireSemanticIntegrity(in: db)
        }
        try destination.close()
        return try Data(contentsOf: image, options: .mappedIfSafe)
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

    static func upsertTombstone(
        db: Database,
        content: String,
        reason: String?,
        embedding: [Float]?,
        embeddingEpoch: String?,
        rejectedAt: String = NativeTimestampFormat.fractionalZulu(Date())
    ) throws {
        let hash = contentHash(content)
        try db.execute(sql: """
            INSERT OR REPLACE INTO tombstones
              (content_hash, content, rejected_at, reason, embedding, embedding_epoch)
            VALUES (
              ?, ?, ?, COALESCE((SELECT reason FROM tombstones WHERE content_hash = ? AND \(forgottenMemorySQL)), ?),
              COALESCE(?, (SELECT embedding FROM tombstones WHERE content_hash = ?)),
              COALESCE(?, (SELECT embedding_epoch FROM tombstones WHERE content_hash = ?))
            )
        """, arguments: [
            hash, content, rejectedAt, hash, reason,
            encodeEmbedding(embedding), hash,
            embeddingEpoch, hash,
        ])
    }

    public func isTombstoned(content: String) async throws -> Bool {
        try await dbPool.read { db in
            try Self.isTombstoned(content: content, in: db)
        }
    }

    static func isTombstoned(content: String, in db: Database, matching predicate: String = "1") throws -> Bool {
        try Bool.fetchOne(db, sql: "SELECT \(tombstoneExistsSQL(hash: "?", matching: predicate))", arguments: [contentHash(content)]) == true
    }

    static func tombstoneExistsSQL(hash: String, matching predicate: String = "1") -> String {
        "EXISTS (SELECT 1 FROM tombstones WHERE content_hash = \(hash) AND (\(predicate)))"
    }

    func tombstonesOwingVectors(limit: Int, epoch: MemoryEmbeddingEpoch) async throws -> [(hash: String, content: String)] {
        try await dbPool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT content_hash, content FROM tombstones
                WHERE embedding IS NULL AND TRIM(COALESCE(content, '')) <> ''
                  AND NOT EXISTS (SELECT 1 FROM memory_embedding_failures f
                    WHERE f.kind = 'tombstone' AND f.row_id = tombstones.content_hash
                      AND f.content = CAST(tombstones.content AS BLOB) AND f.epoch = ?)
                ORDER BY rowid LIMIT ?
                """, arguments: [epoch.rawValue, max(1, limit)]).map { row -> (hash: String, content: String) in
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
            let landed = db.changesCount > 0
            if landed { try Self.clearEmbeddingFailure(in: db, kind: .tombstone, id: hash) }
            return landed
        }
    }

    static func requireTombstoneVectors(in db: Database) throws {
        for failed in try Row.fetchAll(db, sql: """
            SELECT f.row_id, f.reason FROM memory_embedding_failures f
            JOIN tombstones t ON f.row_id = t.content_hash AND f.content = CAST(t.content AS BLOB)
            JOIN memory_embedding_state s ON s.id = 1 AND s.active_epoch = f.epoch
            WHERE f.kind = 'tombstone' AND t.embedding IS NULL ORDER BY f.row_id
            """) {
            let id: String = try failed.decode(forColumn: "row_id")
            let reason: String = try failed.decode(forColumn: "reason")
            nativeLog("[memory-tombstone] semantic gap %@: %@; exact-hash suppression remains active", id, reason)
        }
        if try Bool.fetchOne(db, sql: """
            SELECT EXISTS(SELECT 1 FROM tombstones
                WHERE embedding IS NULL AND TRIM(COALESCE(content, '')) <> ''
                  AND NOT EXISTS (SELECT 1 FROM memory_embedding_failures f
                    JOIN memory_embedding_state s ON s.id = 1 AND s.active_epoch = f.epoch
                    WHERE f.kind = 'tombstone' AND f.row_id = tombstones.content_hash
                      AND f.content = CAST(tombstones.content AS BLOB)))
            """) == true {
            throw MemoryStorageError.searchFailure("Forgotten claims are awaiting their search vectors.",
                code: "memory_search_index_updating", instruction: "Allow memory search convergence to finish before comparing forgotten claims again.")
        }
    }

    static func requireNotTombstoned(_ memory: StoredMemory, in db: Database, cached: TombstoneIndex?) throws {
        if try isTombstoned(content: memory.content, in: db) { throw MemoryStorageError.tombstoned(memory.id) }
        if let embedding = memory.embedding,
           try tombstoneMatch(
               db: db, content: memory.content, query: embedding, cached: cached, queryEpoch: memory.embeddingEpoch
           ) {
            throw MemoryStorageError.tombstoned(memory.id)
        }
    }

    public func matchesTombstone(
        content: String,
        embedding query: [Float],
        embeddingEpoch queryEpoch: MemoryEmbeddingEpoch? = nil
    ) async throws -> Bool {
        let cached = try await readTombstoneIndex()
        return try await dbPool.read { db in
            try Self.tombstoneMatch(
                db: db,
                content: content,
                query: query,
                cached: cached, queryEpoch: queryEpoch?.rawValue
            )
        }
    }

    static func tombstoneMatch(
        db: Database,
        content: String,
        query: [Float],
        cached: TombstoneIndex?,
        queryEpoch: String?
    ) throws -> Bool {
        guard !query.isEmpty else { return false }
        try requireTombstoneVectors(in: db)
        let activeEpoch = try embeddingEpochState(in: db).activeEpoch
        if let activeEpoch, queryEpoch != activeEpoch {
            throw MemoryStorageError.embeddingEpochMismatch(expected: activeEpoch, actual: queryEpoch)
        }
        let index = try loadTombstoneIndex(in: db, epoch: activeEpoch, cached: cached)
        let matrix = index.matrices[query.count]
        let scores = VectorReading(query).flatMap { reading in matrix?.score([reading]).cosines.first }
        for (i, entry) in index.entries.enumerated() {
            guard entry.width == query.count else {
                throw MemoryStorageError.databaseUnavailable("""
                    Rejection vector dimensions do not match the active memory model; repair the tombstone before semantic admission.
                    """)
            }
            if let row = matrix?.index[i], let scores, scores[row] >= memoryNearVerbatimSimilarity,
               semanticDuplicate(content, entry.content, similarity: scores[row]) { return true }
        }
        if let failure = index.failure { throw failure }
        return false
    }

    struct TombstoneIndex: Sendable {
        let generation: Int64
        let epoch: String?
        let entries: [(content: String, width: Int)]
        let matrices: [Int: VectorMatrix<Int>]
        let failure: (any Error)?
    }

    func readTombstoneIndex() async throws -> TombstoneIndex {
        let cached = tombstoneIndex
        return try await tombstoneRead.read {
            try await dbPool.read { db in
                try Self.loadTombstoneIndex(in: db, epoch: Self.embeddingEpochState(in: db).activeEpoch, cached: cached)
            }
        } publish: { tombstoneIndex = $0 }
    }

    private static func loadTombstoneIndex(in db: Database, epoch: String?, cached: TombstoneIndex?) throws -> TombstoneIndex {
        guard let generation = try Int64.fetchOne(db, sql: "SELECT value FROM memory_metadata WHERE key = 'tombstone_generation'") else {
            throw MemoryStorageError.databaseUnavailable("Tombstone generation is missing.")
        }
        if let cached, cached.generation == generation, cached.epoch == epoch { return cached }
        var sql = "SELECT content, embedding FROM tombstones WHERE embedding IS NOT NULL"
        var arguments: StatementArguments = []
        if let epoch {
            sql += " AND embedding_epoch = ?"
            arguments = [epoch]
        }
        var entries: [(content: String, width: Int)] = []
        var vectors: [(Int, VectorReading)] = []
        var failure: (any Error)?
        let cursor = try Row.fetchCursor(db, sql: sql, arguments: arguments)
        while let row = try cursor.next() {
            do {
                guard let values = try decodeEmbedding(row.decode(forColumn: "embedding")) else {
                    throw MemoryStorageError.databaseUnavailable("Missing rejection vector.")
                }
                let content: String = try row.decode(forColumn: "content")
                if let reading = VectorReading(values) { vectors.append((entries.count, reading)) }
                entries.append((content, values.count))
            } catch {
                failure = error
                break
            }
        }
        return TombstoneIndex(generation: generation, epoch: epoch, entries: entries,
                              matrices: VectorMatrix.grouped(vectors, centering: false), failure: failure)
    }
}
