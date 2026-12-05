import Foundation
import GRDB
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MemoryStorage+OwedVectors.swift` | Queries missing vectors and settles late landings and refusals |

extension MemoryStorage {
    public func memoriesOwingVectors(limit: Int, epoch: MemoryEmbeddingEpoch,
                                    afterRowID: Int64? = nil) async throws -> [(rowID: Int64, id: String, content: String)] {
        try await dbPool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT rowid AS row_id, id, content FROM memories
                WHERE embedding IS NULL AND status = 'active' AND TRIM(COALESCE(content, '')) <> ''
                  AND (? IS NULL OR rowid > ?)
                  AND NOT EXISTS (SELECT 1 FROM memory_embedding_failures f
                    WHERE f.kind = 'memory' AND f.row_id = memories.id
                      AND f.content = CAST(memories.content AS BLOB) AND f.epoch = ?)
                ORDER BY rowid LIMIT ?
                """, arguments: [afterRowID, afterRowID, epoch.rawValue, max(1, limit)])
                .map { row in
                    (try row.decode(forColumn: "row_id"), try row.decode(forColumn: "id"), try row.decode(forColumn: "content"))
                }
        }
    }

    enum OwedVectorLanding { case landed, archived(reason: String), unreadable(reason: String), conflictingReviews(reason: String), superseded }

    /// Land owed vectors under warm-write checks in one exact-content transaction. Newer writes win; rejected paraphrases and collapsed duplicates retain their
    /// archival reason. Unreadable supersession intent leaves the row and its targets untouched.
    func landOwedVector(id: String, content: String, vector: [Float],
                        epoch: MemoryEmbeddingEpoch) async throws -> OwedVectorLanding {
        let tombstones = try await readTombstoneIndex()
        let (outcome, changed) = try await dbPool.write { db -> (OwedVectorLanding, [StoredMemory]) in
            guard var owed = try Row.fetchOne(db, sql: """
                SELECT * FROM memories WHERE id = ? AND embedding IS NULL AND content = ? AND status = 'active'
                """, arguments: [id, content]).map(Self.decodeMemory) else { return (.superseded, []) }
            try Self.requireWritableEpoch(in: db, vector: vector, epoch: epoch.rawValue)
            let supersessions: [SupersedingAcceptance]
            do {
                supersessions = try Self.owedSupersessions(owed.metadata)
            } catch let error as ToolFailureError where error.code == "memory_supersession_stale" {
                return (.unreadable(reason: error.message), [])
            }
            owed.embedding = vector
            owed.embeddingEpoch = epoch.rawValue
            var reason: String?
            var folded: StoredMemory?
            var demoted: [StoredMemory] = []
            // Preserve caller-owned IDs through admission, matching warm-write identity.
            let preservesID = Self.metadataFlag(owed.metadata, Self.preservesIDKey)
            do {
                try Self.requireNotTombstoned(owed, in: db, cached: tombstones)
            } catch MemoryStorageError.tombstoned {
                reason = "a rejected claim, found when its owed vector landed"
            }
            var duplicate: StoredMemory?
            if reason == nil, !preservesID,
               var row = try Self.admissionDuplicate(of: owed, excludingIDs: [id] + supersessions.map(\.targetId), in: db) {
                do {
                    if let conflict = try Self.deferSupersessions(supersessions, on: &row) { return (.conflictingReviews(reason: conflict.message), []) }
                } catch let error as ToolFailureError where error.code == "memory_supersession_stale" {
                    return (.unreadable(reason: "Duplicate \(row.id): \(error.message)"), [])
                }
                duplicate = row
            }
            if reason == nil, duplicate != nil || !supersessions.isEmpty {
                try db.inSavepoint {
                    if let duplicate {
                        try Self.recordCorrectionOccurrence(metadata: owed.metadata, rowID: owed.id, createdAt: owed.createdAt, on: duplicate.id, in: db)
                        folded = try Self.foldDuplicate(dataRoot: self.dataRoot, owed, into: duplicate, in: db, tombstones: tombstones, carryingHistory: true)
                        reason = "folded into \(duplicate.id), a duplicate found when its owed vector landed"
                        if Self.metadataFlag(duplicate.metadata, Self.pendingAdmissionKey) { return .commit }
                    }
                    var replacement = folded ?? owed
                    do {
                        demoted = try Self.demoteSuperseded(dataRoot: self.dataRoot, supersessions, by: &replacement, in: db)
                    } catch let error as ToolFailureError where error.code == "memory_supersession_stale" {
                        folded = nil
                        reason = error.message
                        return .rollback
                    }
                    if folded != nil { folded = replacement } else { owed = replacement }
                    return .commit
                }
            }
            guard let reason else {
                try Self.clearEmbeddingFailure(in: db, kind: .memory, id: id)
                try db.execute(sql: """
                    UPDATE memories SET embedding = ?, embedding_epoch = ?,
                        metadata_json = json_remove(metadata_json, '$.\(Self.preservesIDKey)', '$.\(Self.pendingAdmissionKey)',
                            '$.\(Self.pendingSupersedesKey)')
                    WHERE id = ?
                    """, arguments: [Self.encodeEmbedding(vector), epoch.rawValue, id])
                let landed = try Row.fetchOne(db, sql: "SELECT * FROM memories WHERE id = ?", arguments: [id])
                    .map(Self.decodeMemory)
                return (.landed, [landed].compactMap { $0 } + demoted)
            }
            let archived = try Self.archiveMemory(owed, reason: reason, in: db)
            return (.archived(reason: reason), [archived, folded].compactMap { $0 } + demoted)
        }
        await pokeProjectionHooks(changed)
        return outcome
    }

    /// An owed row whose admission Trust refused is archived with the refusal as its reason, so the fill goes on to the next row.
    func archiveRefusedOwed(id: String, content: String, reason: String) async throws {
        let archived: StoredMemory? = try await dbPool.write { db in
            guard let owed = try Row.fetchOne(db, sql: """
                SELECT * FROM memories WHERE id = ? AND embedding IS NULL AND content = ? AND status = 'active'
                """, arguments: [id, content]).map(Self.decodeMemory) else { return nil }
            return try Self.archiveMemory(owed, reason: reason, in: db)
        }
        guard let archived else { return }
        await pokeProjectionHooks([archived], regenerateUserMD: false)
    }

    static func archiveMemory(_ memory: StoredMemory, reason: String, in db: Database) throws -> StoredMemory {
        var metadata: [String: JSONValue] = [:]
        if case .object(let current)? = memory.metadata { metadata = current }
        metadata["archived_reason"] = .string(reason)
        try db.execute(sql: """
            UPDATE memories SET status = 'archived', updated_at = ?, metadata_json = ? WHERE id = ?
            """, arguments: [NativeTimestampFormat.fractionalZulu(Date()), Self.encodeMetadata(.object(metadata)), memory.id])
        guard let archived = try Row.fetchOne(db, sql: "SELECT * FROM memories WHERE id = ?", arguments: [memory.id]).map(Self.decodeMemory) else {
            throw MemoryStorageError.databaseUnavailable("archived memory is missing")
        }
        return archived
    }
}
