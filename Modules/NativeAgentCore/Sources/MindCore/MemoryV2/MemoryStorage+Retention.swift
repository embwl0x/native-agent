import Foundation
import GRDB
import PersistenceCore
// Blueprint: | `MemoryStorage+Retention.swift` | Active-memory bound, eviction order and persisted archival |

public let memoryStoredRowCap = 2_000

extension MemoryStorage {

    /// Archive active overflow under the canonical write transaction without rejection tombstones.
    @discardableResult
    static func pruneMemoriesToBound(
        in db: Database,
        limit: Int = memoryStoredRowCap,
        preservingIDs: Set<String> = []
    ) throws -> [StoredMemory] {
        let boundedLimit = max(1, limit)
        guard let count = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM memories WHERE status = 'active'") else {
            throw MemoryStorageError.databaseUnavailable("active memory count is missing")
        }
        let overflow = count - boundedLimit
        guard overflow > 0 else { return [] }
        // Lineage, pending admissions and their replacement targets stay intact; refuse if disposable capacity is insufficient.
        let protected = preservingIDs.map { _ in "?" }.joined(separator: ", ")
        let exclude = protected.isEmpty ? "" : "AND id COLLATE memory_curation_order NOT IN (\(protected))"
        var arguments = StatementArguments(preservingIDs)
        arguments += [overflow]
        let victimIDs = try String.fetchAll(db, sql: """
            SELECT id FROM memories
            WHERE status = 'active' AND json_extract(metadata_json, '$.superseded_by') IS NULL
              AND json_extract(metadata_json, '$.corrected_by') IS NULL
              AND json_extract(metadata_json, '$.\(pendingAdmissionKey)') IS NOT 1
              AND id NOT IN (SELECT json_extract(owed.value, '$.id')
                             FROM memories p, json_each(p.metadata_json, '$.\(pendingSupersedesKey)') owed
                             WHERE json_extract(owed.value, '$.id') IS NOT NULL)
              \(exclude)
            ORDER BY memory_retention_rank(lifecycle, json_type(metadata_json, '$.pinned'), json_extract(metadata_json, '$.kind')),
                     COALESCE(last_used_at, updated_at) COLLATE memory_curation_order,
                     created_at COLLATE memory_curation_order, id COLLATE memory_curation_order, rowid
            LIMIT ?
            """, arguments: arguments)
        guard victimIDs.count == overflow else { throw MemoryStorageError.capacityExceeded }
        let evicted = try victimIDs.map { id in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM memories WHERE id = ?", arguments: [id]) else {
                throw MemoryStorageError.databaseUnavailable("Capacity eviction row is missing.")
            }
            return try decodeMemory(row)
        }
        // Admission must not trade protected tissue for a lower-priority row.
        if evicted.contains(where: { retentionEvictionRank($0) == 4 }) {
            for id in preservingIDs {
                guard let admitted = try Row.fetchOne(db, sql: "SELECT * FROM memories WHERE id = ?", arguments: [id]).map(Self.decodeMemory) else {
                    throw MemoryStorageError.databaseUnavailable("admitted memory is missing")
                }
                if retentionEvictionRank(admitted) < 4 { throw MemoryStorageError.capacityExceeded }
            }
        }
        return try evicted.map { try Self.archiveMemory($0, reason: "capacity", in: db) }
    }

    private static func retentionEvictionRank(_ memory: StoredMemory) -> Int {
        retentionEvictionRank(lifecycle: memory.lifecycle,
                              pinned: memory.metadata?.objectValue?["pinned"] == .bool(true),
                              kind: memory.metadata?.objectValue?["kind"]?.stringValue)
    }

    static func retentionEvictionRank(lifecycle raw: String?, pinned: Bool, kind: String?) -> Int {
        let lifecycle = MemoryLifecycle.normalized(raw)
        if MemoryLifecycle.recallExcluded.contains(lifecycle) { return 1 }
        if lifecycle == MemoryLifecycle.temporary
            || lifecycle == MemoryLifecycle.inferred
            || lifecycle == MemoryLifecycle.stale {
            return 2
        }
        if pinned { return 4 }
        if let kind, ["identity", "correction"].contains(kind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
            return 4
        }
        return 3
    }
}
