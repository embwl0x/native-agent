import Foundation
import GRDB
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MemoryStorage+Curation.swift` | Paged memory curation, standing candidates, filtering and status counts |

extension MemoryStorage {
    private static let missingRoots = "coalesce(json_array_length(metadata_json, '$.\(MemoryRoot.key)'), 0) = 0"

    func listMemoryRecords(kind: String?, standingOnly: Bool = false) async throws -> [MemoryRecord] {
        try await dbPool.read { db in
            let selection = standingOnly ? """
                WHERE CASE WHEN json_valid(metadata_json) THEN
                    \(Self.missingRoots)
                    OR (status = 'active' AND (json_type(metadata_json, '$.pinned') = 'true'
                                          OR json_extract(metadata_json, '$.kind') = 'correction'))
                ELSE 1 END
                """ : ""
            return try Row.fetchAll(db, sql: """
                SELECT \(Self.memoryProjectionColumns) FROM memories \(selection) ORDER BY created_at DESC
                """).compactMap { row in
                let memory = try Self.decodeMemoryProjection(row)
                guard MemoryLifecycle.isRecallEligible(memory.lifecycle),
                      kind == nil || MemoryRecallScoring.kind(of: memory.metadata) == kind else { return nil }
                return MemoryRecord(stored: memory)
            }
        }
    }

    package func activeMemoryDueDates() async throws -> [Date] {
        try await dbPool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT \(Self.memoryProjectionColumns) FROM memories
                WHERE status = 'active' AND CASE WHEN json_valid(metadata_json) THEN
                    \(Self.missingRoots) OR json_type(metadata_json, '$.\(MemoryDueDateStamp.dueAtKey)') IS NOT NULL
                ELSE 1 END
                ORDER BY created_at DESC
                """).compactMap { row in
                let memory = try Self.decodeMemoryProjection(row)
                guard MemoryLifecycle.isRecallEligible(memory.lifecycle) else { return nil }
                return MemoryDueDateStamp.dueAt(in: memory.metadata)
            }
        }
    }

    public func listMemories(
        persona: String? = nil,
        status: String? = "active",
        limit: Int? = nil,
        keepingGraduated: Bool = false,
        pinnedOnly: Bool = false
    ) async throws -> [StoredMemory] {
        try await dbPool.read { db in
            var sql = "SELECT * FROM memories WHERE 1=1"
            var args: [DatabaseValueConvertible] = []
            if let persona { sql += " AND persona_id = ?"; args.append(persona) }
            if let status { sql += " AND status = ?"; args.append(status) }
            if status == "active" {
                sql += " AND (lifecycle NOT IN \(MemoryLifecycle.recallExcludedSQL)"
                    + (keepingGraduated ? " OR lifecycle = '\(MemoryLifecycle.graduated)')" : ")")
            }
            if pinnedOnly { sql += " AND json_extract(metadata_json, '$.pinned') = 1" }
            sql += " ORDER BY created_at DESC"
            if let limit { sql += " LIMIT ?"; args.append(limit) }
            let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args))
            return try rows.map(Self.decodeMemory)
        }
    }

    public static func isRecoverable(_ record: MemoryRecord) -> Bool {
        let lifecycle = MemoryLifecycle.normalized(record.lifecycle)
        return lifecycle == MemoryLifecycle.corrected || lifecycle == MemoryLifecycle.graduated
            || (record.status == "archived" && MemoryLifecycle.isRecallEligible(lifecycle))
    }

    public func curationPage(
        archived: Bool, kind: String?, pinned: Bool? = nil, surface: String, persona: String?, newestFirst: Bool,
        afterKey: (String, String)?, offset: Int, limit: Int
    ) async throws -> (records: [MemoryRecord], total: Int, nextOffset: Int) {
        try await dbPool.read { db in
            let now = Date()
            let direction = newestFirst ? "DESC" : "ASC"
            let order = "created_at COLLATE memory_curation_order \(direction), id COLLATE memory_curation_order \(direction)"
            let pinFilter = pinned == true ? "WHERE json_type(metadata_json, '$.pinned') = 'true'" : ""
            let cursor = try Row.fetchCursor(db, sql: """
                SELECT id, persona_id, created_at, status, lifecycle, metadata_json, valid_from, valid_to
                FROM memories \(pinFilter) ORDER BY \(order)
                """)
            var ids: [String] = []
            var total = 0
            var start = afterKey == nil ? offset : 0
            while let row = try cursor.next() {
                let stored = try StoredMemory(
                    id: row.decode(forColumn: "id"), content: "",
                    personaId: row.decode(forColumn: "persona_id"),
                    createdAt: row.decode(forColumn: "created_at"),
                    status: row.decode(forColumn: "status"),
                    lifecycle: row.decode(forColumn: "lifecycle") ?? MemoryLifecycle.confirmed,
                    validFrom: row.decode(forColumn: "valid_from"),
                    validTo: row.decode(forColumn: "valid_to"),
                    metadata: Self.decodeMetadata(row.decode(forColumn: "metadata_json"))
                )
                try Self.validateTemporalEvidence(stored)
                let record = MemoryRecord(stored: stored)
                guard archived ? Self.isRecoverable(record)
                    : record.status == "active" && MemoryLifecycle.isRecallEligible(record.lifecycle)
                        && !Self.metadataFlag(record.extras, Self.pendingAdmissionKey)
                        && MemoryRecallScoring.hasStarted(validFrom: record.validFrom, at: now)
                        && MemoryRecordDisclosurePolicy.isTemporallyEligible(validTo: record.validTo, at: now),
                    kind == nil || record.memoryKind == kind,
                    pinned == nil || (record.pinned == true) == pinned,
                    MemoryRecordDisclosurePolicy.classify(
                        personaID: record.personaId, status: archived ? "active" : record.status,
                        lifecycle: archived ? nil : record.lifecycle, tags: record.tags, metadata: record.extras
                    )?.permits(surface: surface, personaID: persona) == true else { continue }
                let index = total
                total += 1
                if let key = afterKey,
                   newestFirst ? (record.createdAt, record.id) >= key : (record.createdAt, record.id) <= key {
                    start += 1
                    continue
                }
                if index >= start, ids.count < limit { ids.append(record.id) }
            }
            let records = try ids.isEmpty ? [] : Row.fetchAll(db,
                sql: """
                    SELECT \(Self.memoryProjectionColumns) FROM memories
                    WHERE id IN (\(ids.map { _ in "?" }.joined(separator: ","))) ORDER BY \(order)
                    """,
                arguments: StatementArguments(ids)
            ).map(Self.decodeMemoryProjection).map(MemoryRecord.init(stored:))
            return (records, total, start + records.count)
        }
    }

    public func statusCounts() async throws -> (memories: Int, active: Int, pinned: Int, pendingProposals: Int) {
        try await dbPool.read { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT COUNT(*) AS memories,
                    COUNT(CASE WHEN status = 'active'
                        AND lifecycle NOT IN \(MemoryLifecycle.recallExcludedSQL) THEN 1 END) AS active,
                    COUNT(CASE WHEN json_type(metadata_json, '$.pinned') = 'true' THEN 1 END) AS pinned,
                    (SELECT COUNT(*) FROM proposals WHERE status = 'pending' AND \(Self.visibleProposalSQL)) AS pending
                FROM memories
                """) else { throw MemoryStorageError.databaseUnavailable("Memory status aggregate is missing") }
            return (row["memories"], row["active"], row["pinned"], row["pending"])
        }
    }
}
