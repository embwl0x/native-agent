import Foundation
import GRDB
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MemoryStorage+Curation.swift` | Paged memory curation, standing candidates, filtering and status counts |

extension MemoryStorage {
    static let missingRoots = "coalesce(json_array_length(metadata_json, '$.\(MemoryRoot.key)'), 0) = 0"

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

    public func listMemories(
        persona: String? = nil,
        status: String? = "active",
        limit: Int? = nil,
        keepingGraduated: Bool = false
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
            sql += " ORDER BY created_at DESC"
            if let limit { sql += " LIMIT ?"; args.append(limit) }
            let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args))
            return try rows.map(Self.decodeMemory)
        }
    }

    public static func isRecoverable(_ record: MemoryRecord) -> Bool {
        let lifecycle = MemoryLifecycle.normalized(record.lifecycle)
        return lifecycle == MemoryLifecycle.corrected || lifecycle == MemoryLifecycle.graduated
            || (record.status == "archived" && MemoryLifecycle.isRecallEligible(lifecycle)) || record.hasEnded()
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
                SELECT \(Self.memoryListingColumns)
                FROM memories \(pinFilter) ORDER BY \(order)
                """)
            var chosen: [StoredMemory] = []
            var total = 0
            var start = afterKey == nil ? offset : 0
            while let row = try cursor.next() {
                let stored = try Self.decodeMemoryListing(row)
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
                if index >= start, chosen.count < limit { chosen.append(stored) }
            }
            guard !chosen.isEmpty else { return ([], total, start) }
            let ids = String(decoding: try JSONEncoder().encode(chosen.map(\.id)), as: UTF8.self)
            let selected = try Row.fetchCursor(db, sql: """
                WITH page AS (SELECT key AS position, value AS chosen_id FROM json_each(?))
                SELECT position, \(Self.memoryDetailColumns)
                FROM page CROSS JOIN memories ON memories.id = page.chosen_id ORDER BY position
                """, arguments: [ids])
            var records: [MemoryRecord] = []
            while let row = try selected.next() {
                let position = try row.decode(Int.self, forColumn: "position")
                let result = try Self.decodeMemoryWithRoots(row, listing: chosen[position])
                records.append(MemoryRecord(stored: result.memory))
            }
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
