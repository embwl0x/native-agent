import Foundation
import GRDB
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MemoryStorage+OwedVectors.swift` | Queries missing vectors and settles late landings and refusals; a damaged saved vector is said and owed again |

extension MemoryStorage {
    static func oweDamagedVectors(in db: Database) throws {
        let dimensions = try embeddingEpochState(in: db).dimensions
        let keepsID = ", metadata_json = json_set(COALESCE(metadata_json, '{}'), '$.\(preservesIDKey)', json('true'))"
        var damaged = 0
        for (table, admitted) in [("memories", keepsID), ("proposals", ""), ("tombstones", "")] {
            try db.execute(sql: """
                UPDATE \(table) SET embedding = NULL, embedding_epoch = NULL\(admitted)
                WHERE embedding IS NOT NULL AND NOT usable_vector(embedding, ?)
                """, arguments: [dimensions])
            damaged += db.changesCount
        }
        VectorMath.sayDamaged(damaged, in: "memory")
    }

    public func memoriesOwingVectors(limit: Int, afterRowID: Int64? = nil) async throws -> [(rowID: Int64, id: String, content: String)] {
        try await dbPool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT rowid AS row_id, id, content FROM memories
                WHERE embedding IS NULL AND status = 'active' AND TRIM(COALESCE(content, '')) <> ''
                  AND (? IS NULL OR rowid > ?)
                ORDER BY rowid LIMIT ?
                """, arguments: [afterRowID, afterRowID, max(1, limit)])
                .map { row in
                    (try row.decode(forColumn: "row_id"), try row.decode(forColumn: "id"), try row.decode(forColumn: "content"))
                }
        }
    }

    enum OwedVectorLanding {
        case landed, archived(reason: String), archivedSteeringRefusal(reason: String), unreadable(reason: String)
        case conflictingReviews(reason: String), superseded
    }

    func landOwedVector(id: String, content: String, vector: [Float],
                        epoch: MemoryEmbeddingEpoch) async throws -> OwedVectorLanding {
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
            let preservesID = Self.metadataFlag(owed.metadata, Self.preservesIDKey)
            do {
                try Self.requireNotTombstoned(owed, in: db)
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
                var steeringRefusal: ToolFailureError?
                try db.inSavepoint {
                    if let duplicate {
                        try Self.recordCorrectionOccurrence(metadata: owed.metadata, rowID: owed.id, createdAt: owed.createdAt, on: duplicate.id, in: db)
                        folded = try Self.foldDuplicate(dataRoot: self.dataRoot, owed, into: duplicate, in: db, carryingHistory: true)
                        reason = "folded into \(duplicate.id), a duplicate found when its owed vector landed"
                        if Self.metadataFlag(duplicate.metadata, Self.pendingAdmissionKey) { return .commit }
                    }
                    var replacement = folded ?? owed
                    do {
                        demoted = try Self.demoteSuperseded(dataRoot: self.dataRoot, supersessions, by: &replacement, in: db)
                    } catch let refusal as ToolFailureError where refusal.code == "memory_restatement_steered" {
                        steeringRefusal = refusal
                        return .rollback
                    } catch let error as ToolFailureError where error.code == "memory_supersession_stale" {
                        folded = nil
                        reason = error.message
                        return .rollback
                    }
                    if folded != nil { folded = replacement } else { owed = replacement }
                    return .commit
                }
                if let steeringRefusal {
                    let archived = try Self.archiveMemory(owed, reason: steeringRefusal.message, in: db)
                    return (.archivedSteeringRefusal(reason: steeringRefusal.message), [archived])
                }
            }
            guard let reason else {
                try db.execute(sql: """
                    UPDATE memories SET embedding = ?, embedding_epoch = ?,
                        metadata_json = json_remove(metadata_json, '$.\(Self.preservesIDKey)', '$.\(Self.pendingAdmissionKey)',
                            '$.\(Self.pendingSupersedesKey)')
                    WHERE id = ?
                    """, arguments: [Self.encodeEmbedding(vector), epoch.rawValue, id])
                try self.classifyPassages(owed, in: db, converging: true)
                let landed = try Row.fetchOne(db, sql: "SELECT * FROM memories WHERE id = ?", arguments: [id])
                    .map(Self.decodeMemory)
                return (.landed, [landed].compactMap { $0 } + demoted)
            }
            if let folded { try self.classifyPassages(folded, in: db, converging: true) }
            let archived = try Self.archiveMemory(owed, reason: reason, in: db)
            return (.archived(reason: reason), [archived, folded].compactMap { $0 } + demoted)
        }
        await pokeProjectionHooks(changed)
        return outcome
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
