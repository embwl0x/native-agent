import Foundation
import Synchronization
import NativeAgentShared
import GRDB
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MemoryStorage+EmbeddingEpoch.swift` | `MemoryStorage`: atomic corpus activation and the action index |

extension MemoryStorage {
    struct ActionEmbeddingIndex: Sendable {
        let epoch: MemoryEmbeddingEpoch
        let revision: UUID
        let vectors: [String: [Float]]
    }

    func actionEmbeddingIndex(epoch: MemoryEmbeddingEpoch) async throws -> ActionEmbeddingIndex {
        try await actionIndexRead.read {
            let path = dbPool.path
            let revision = Self.actionIndexCommits.withLock { commits in
                if let known = commits[path] { return known }
                let first = UUID()
                commits[path] = first
                return first
            }
            if let actionIndex, actionIndex.epoch == epoch, actionIndex.revision == revision { return actionIndex }
            return try await dbPool.read { db in
                var vectors: [String: [Float]] = [:]
                var damaged = 0
                let vectorRows = try Row.fetchCursor(db, sql: "SELECT text_hash, vector FROM action_embeddings WHERE epoch = ?",
                                                     arguments: [epoch.rawValue])
                while let row = try vectorRows.next() {
                    guard let vector = try VectorMath.saved(row.decode(forColumn: "vector")) else { damaged += 1; continue }
                    vectors[try row.decode(forColumn: "text_hash")] = vector
                }
                VectorMath.sayDamaged(damaged, in: "the action index")
                return ActionEmbeddingIndex(epoch: epoch, revision: revision, vectors: vectors)
            }
        } publish: { actionIndex = $0 }
    }

    private nonisolated func fenceActionIndexCommit(in db: Database) {
        let path = dbPool.path
        db.afterNextTransaction { _ in Self.actionIndexCommits.withLock { $0[path] = UUID() } }
    }

    public func writeActionEmbeddings(_ vectors: [String: [Float]], epoch: MemoryEmbeddingEpoch,
                                      retaining hashes: Set<String>? = nil) async throws {
        let changed = try await dbPool.write { db in
            let before = db.totalChangesCount
            for (hash, vector) in vectors {
                try VectorMath.requireUsable(vector)
                try db.execute(sql: "INSERT OR REPLACE INTO action_embeddings (epoch, text_hash, vector) VALUES (?, ?, ?)",
                               arguments: [epoch.rawValue, hash, Self.encodeEmbedding(vector)])
            }
            if let hashes {
                let retained = String(decoding: try JSONEncoder().encode(hashes), as: UTF8.self)
                try db.execute(sql: """
                    DELETE FROM action_embeddings
                    WHERE epoch <> ? OR text_hash NOT IN (SELECT value FROM json_each(?))
                    """, arguments: [epoch.rawValue, retained])
            }
            guard db.totalChangesCount != before else { return false }
            self.fenceActionIndexCommit(in: db)
            return true
        }
        if changed { actionIndexRead.write { actionIndex = nil } }
    }


    public func embeddingCorpusSnapshot() async throws -> [MemoryEmbeddingCorpusRow] {
        try await dbPool.read { db in try Self.embeddingCorpus(in: db) }
    }

    public func embeddingEpochState() async throws -> MemoryEmbeddingEpochState {
        try await dbPool.read { db in try Self.embeddingEpochState(in: db) }
    }

    public func activateEmbeddingEpoch(
        _ epoch: MemoryEmbeddingEpoch,
        dimensions: Int,
        staged: [MemoryEmbeddingStagedRow],
        activationProbe: [Float]?
    ) async throws -> MemoryEmbeddingEpochActivationReport {
        let activatedAt = NativeTimestampFormat.fractionalZulu(Date())
        let report = try await dbPool.write { db -> MemoryEmbeddingEpochActivationReport in
            let prior = try Self.embeddingEpochState(in: db)
            let live = try Self.embeddingCorpus(in: db)
            let liveByKey = Dictionary(uniqueKeysWithValues: live.map { (Self.corpusKey($0.kind, $0.id), $0) })
            var stagedByKey: [String: MemoryEmbeddingStagedRow] = [:]
            guard dimensions > 0 else {
                throw MemoryStorageError.embeddingActivationInvalid(.unusableCandidate, "invalid provider dimensions")
            }
            for item in staged {
                let key = Self.corpusKey(item.row.kind, item.row.id)
                guard stagedByKey[key] == nil else {
                    throw MemoryStorageError.embeddingActivationInvalid(.unusableCandidate, "duplicate staged row \(key)")
                }
                guard let current = liveByKey[key], current.contentHash == item.row.contentHash else {
                    throw MemoryStorageError.embeddingActivationInvalid(.corpusDrift, "canonical content drifted for \(key)")
                }
                do { try VectorMath.requireUsable(item.vector, dimensions: dimensions) }
                catch { throw MemoryStorageError.embeddingActivationInvalid(.unusableCandidate, "\(key): \(error.localizedDescription)") }
                stagedByKey[key] = item
            }
            guard stagedByKey.count == liveByKey.count else {
                let missing = Set(liveByKey.keys).subtracting(stagedByKey.keys).sorted().prefix(3)
                throw MemoryStorageError.embeddingActivationInvalid(
                    .corpusDrift,
                    "candidate covers \(stagedByKey.count)/\(liveByKey.count) rows; missing \(missing.joined(separator: ", "))"
                )
            }

            if live.isEmpty {
                guard let activationProbe else {
                    throw MemoryStorageError.embeddingActivationInvalid(.unusableCandidate, "empty corpus has no activation probe")
                }
                do { try VectorMath.requireUsable(activationProbe, dimensions: dimensions) }
                catch { throw MemoryStorageError.embeddingActivationInvalid(.unusableCandidate, "activation probe: \(error.localizedDescription)") }
            }

            for item in staged {
                try Self.updateEmbedding(
                    in: db,
                    kind: item.row.kind,
                    id: item.row.id,
                    embedding: Self.encodeEmbedding(item.vector),
                    epoch: epoch.rawValue
                )
            }
            try db.execute(sql: """
                UPDATE memory_embedding_state SET active_epoch = ?, previous_epoch = ?, activated_at = ?, dimensions = ? WHERE id = 1
            """, arguments: [epoch.rawValue, prior.activeEpoch, activatedAt, dimensions])

            func count(_ kind: MemoryEmbeddingCorpusKind) -> Int {
                staged.lazy.filter { $0.row.kind == kind }.count
            }
            self.fenceActionIndexCommit(in: db)
            return MemoryEmbeddingEpochActivationReport(
                epoch: epoch.rawValue, memories: count(.memory), proposals: count(.proposal), tombstones: count(.tombstone))
        }
        actionIndexRead.write { actionIndex = nil }
        invalidateRecallCache()
        await DerivedStateInvalidationCenter.shared.publish(DerivedSourceChange(
            namespace: "memory-v2",
            stableID: "embedding-epoch",
            operation: .changed,
            canonicalLocator: path.standardizedFileURL.path,
            reason: "embedding_epoch_activated",
            touchedMemoryIDs: Set(staged.lazy.filter { $0.row.kind == .memory }.map(\.row.id))
        ))
        return report
    }

    private static func embeddingCorpus(in db: Database) throws -> [MemoryEmbeddingCorpusRow] {
        var result: [MemoryEmbeddingCorpusRow] = []
        result += try Row.fetchAll(db, sql: """
            SELECT id, content FROM memories WHERE embedding IS NOT NULL OR status <> 'active' ORDER BY id
            """).map {
            try MemoryEmbeddingCorpusRow(kind: .memory, id: $0.decode(forColumn: "id"), content: $0.decode(forColumn: "content"))
        }
        result += try Row.fetchAll(db, sql: "SELECT id, content FROM proposals ORDER BY id").map {
            try MemoryEmbeddingCorpusRow(kind: .proposal, id: $0.decode(forColumn: "id"), content: $0.decode(forColumn: "content"))
        }
        result += try Row.fetchAll(db, sql: "SELECT content_hash, content FROM tombstones WHERE content <> '' ORDER BY content_hash").map {
            try MemoryEmbeddingCorpusRow(kind: .tombstone, id: $0.decode(forColumn: "content_hash"), content: $0.decode(forColumn: "content"))
        }
        return result
    }

    static func embeddingEpochState(in db: Database) throws -> MemoryEmbeddingEpochState {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM memory_embedding_state WHERE id = 1") else {
            throw MemoryStorageError.databaseUnavailable("Memory embedding state is missing")
        }
        return MemoryEmbeddingEpochState(activeEpoch: row["active_epoch"], dimensions: row["dimensions"])
    }

    private static func corpusKey(_ kind: MemoryEmbeddingCorpusKind, _ id: String) -> String {
        "\(kind.rawValue):\(id)"
    }

    private static func updateEmbedding(
        in db: Database,
        kind: MemoryEmbeddingCorpusKind,
        id: String,
        embedding: Data?,
        epoch: String?
    ) throws {
        let table: String
        let key: String
        switch kind {
        case .memory: table = "memories"; key = "id"
        case .proposal: table = "proposals"; key = "id"
        case .tombstone: table = "tombstones"; key = "content_hash"
        }
        try db.execute(
            sql: "UPDATE \(table) SET embedding = ?, embedding_epoch = ? WHERE \(key) = ?",
            arguments: [embedding, epoch, id]
        )
        guard db.changesCount == 1 else {
            throw MemoryStorageError.embeddingActivationInvalid(.unusableCandidate, "failed to update \(corpusKey(kind, id))")
        }
    }

    static func requireWritableEpoch(
        in db: Database,
        vector: [Float]?,
        epoch: String?
    ) throws {
        guard let vector else { return }
        try VectorMath.requireUsable(vector)
        let state = try embeddingEpochState(in: db)
        guard let active = state.activeEpoch, let dimensions = state.dimensions else {
            throw MemoryStorageError.searchFailure("Memory search awaits a validated epoch and dimensions.",
                code: "memory_search_index_updating", instruction: """
                    Allow memory search convergence to activate the selected model; inspect Doctor if it cannot complete.
                    """)
        }
        guard epoch == active else {
            throw MemoryStorageError.embeddingEpochMismatch(expected: active, actual: epoch)
        }
        try VectorMath.requireUsable(vector, dimensions: dimensions)
    }
}
