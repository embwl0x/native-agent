
import Foundation
import NativeAgentShared
import GRDB
import NativeAgentCore
import PersistenceCore
// Blueprint: | `KnowledgeGraphStore+SQLite.swift` | checked canonical SQLite reads and strict bounded graph serialization |

public enum KnowledgeGraphSQLiteLoadError: Error, Sendable {
    case databaseMissing(String)
    case unreadable(path: String, detail: String)
}

extension KnowledgeGraphStore {

    public static let sqlitePageSize = 100
    /// Search is a prompt/UI projection, not an export surface. Candidate SQL is capped before Swift applies the deterministic ranker.
    public static let sqliteSearchCandidateLimit = 2_000
    public static let sqliteSearchQueryMaximumBytes = 4 * 1_024
    public static let sqliteSearchQueryMaximumTokens = 32
    /// A malformed or hub-like graph must not turn one page/entity read into an unbounded prompt/UI payload. Complete snapshots retain the full edge set.
    public static let sqliteIncidentEdgeLimit = 2_000
    public static let sqliteCompleteSnapshotRelationshipLimit = 100_000

    /// Read counts, rows and incident edges in one transaction so the envelope cannot mix graph generations.
    public static func pageFromMemoryV2(
        memoryDir: URL,
        page: Int
    ) async throws -> JSONValue {
        let clampedPage = max(0, page)
        // An overflowing offset returns an empty page after the checked store read.
        let (offset, offsetOverflow) = clampedPage.multipliedReportingOverflow(by: sqlitePageSize)
        return try await withPreparedPool(
            memoryDir: memoryDir
        ) { pool in
            try await pool.read { db in
                let totalEntities = try Int.fetchOne(
                    db, sql: "SELECT COUNT(*) FROM kg_entities"
                ) ?? 0
                let totalEdges = try Int.fetchOne(db, sql: """
                    SELECT COUNT(*)
                    FROM kg_relationships r
                    JOIN kg_entities source ON source.id = r.from_id
                    JOIN kg_entities target ON target.id = r.to_id
                    """) ?? 0
                let rows = offsetOverflow ? [] : try Row.fetchAll(db, sql: """
                    SELECT id, name, type, summary, aliases_json, mention_count,
                           first_seen, last_seen, provenance, metadata_json
                    FROM kg_entities
                    ORDER BY id
                    LIMIT ? OFFSET ?
                    """, arguments: [sqlitePageSize, offset])
                let entities = try rows.compactMap(entityValue)
                let ids = entities.compactMap { value -> String? in
                    guard case .object(let object) = value,
                          case .string(let id)? = object["id"] else { return nil }
                    return id
                }
                let edges: [JSONValue]
                if ids.isEmpty {
                    edges = []
                } else {
                    let placeholders = Array(repeating: "?", count: ids.count)
                        .joined(separator: ",")
                    var edgeArguments: [DatabaseValueConvertible] = ids
                    edgeArguments.append(contentsOf: ids)
                    edgeArguments.append(sqliteIncidentEdgeLimit)
                    let edgeRows = try Row.fetchAll(db, sql: """
                        SELECT r.from_id, r.to_id, r.type, r.weight,
                               r.mention_count, r.provenance, r.metadata_json
                        FROM kg_relationships r
                        JOIN kg_entities source ON source.id = r.from_id
                        JOIN kg_entities target ON target.id = r.to_id
                        WHERE r.from_id IN (\(placeholders))
                           OR r.to_id IN (\(placeholders))
                        ORDER BY r.from_id, r.to_id, r.type
                        LIMIT ?
                        """, arguments: StatementArguments(edgeArguments))
                    edges = try edgeRows.compactMap(edgeValue)
                }
                return .object([
                    "entities": .array(entities),
                    "edges": .array(edges),
                    "total_entities": .int(Int64(totalEntities)),
                    "total_edges": .int(Int64(totalEdges)),
                    "page": .int(Int64(clampedPage)),
                ])
            }
        }
    }

    /// Prefilter by the same matcher before exact Swift ranking; cap well above shipped result limits to bound generic queries.
    @concurrent public static func searchFromMemoryV2(
        memoryDir: URL,
        query: String,
        now: Date = Date()
    ) async throws -> JSONValue {
        let qLower = query.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard qLower.utf8.count <= sqliteSearchQueryMaximumBytes else {
            throw KnowledgeGraphReadError.queryLimitExceeded(
                maximumBytes: sqliteSearchQueryMaximumBytes,
                maximumTokens: sqliteSearchQueryMaximumTokens
            )
        }
        let tokens = knowledgeGraphNameTokens(query).sorted()
        guard !qLower.isEmpty || !tokens.isEmpty else {
            return .object(["results": .array([])])
        }
        guard tokens.count <= sqliteSearchQueryMaximumTokens else {
            throw KnowledgeGraphReadError.queryLimitExceeded(
                maximumBytes: sqliteSearchQueryMaximumBytes,
                maximumTokens: sqliteSearchQueryMaximumTokens
            )
        }
        let needles: [String] = (qLower.isEmpty ? [] : [qLower])
            + tokens.filter { $0 != qLower }
        return try await withPreparedPool(
            memoryDir: memoryDir
        ) { pool in
            try await pool.read { db in
                let clauses = Array(repeating: "instr(s.full_text, ?) > 0", count: needles.count)
                    .joined(separator: " OR ")
                var arguments: [DatabaseValueConvertible] = []
                var indexed = ""
                if needles.allSatisfy({ $0.unicodeScalars.count >= 3 && !$0.utf8.contains(0) }) {
                    indexed = "s.search_id IN (SELECT rowid FROM kg_search_fts(?)) AND"
                    let phrases = needles.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
                    arguments.append(phrases.joined(separator: " OR "))
                }
                arguments.append(contentsOf: needles)
                // Before the candidate cap, order by match class, recency, then id so weaker matches cannot displace stronger ones. Clamp missing, future and
                // malformed timestamps to oldest, matching the Swift reranker's recency rule.
                arguments.append(qLower)
                arguments.append(qLower)
                arguments.append(NativeTimestampFormat.fractionalZulu(now))
                arguments.append(sqliteSearchCandidateLimit)
                let rows = try Row.fetchAll(db, sql: """
                    SELECT id, name, type, summary, aliases_json, mention_count,
                           first_seen, last_seen, provenance, metadata_json
                    FROM kg_entities
                    JOIN kg_search_text s ON s.entity_id = kg_entities.id
                    WHERE \(indexed) (\(clauses))
                    ORDER BY CASE
                        WHEN instr(s.name_text, ?) > 0 THEN 0
                        WHEN instr(s.full_text, ?) > 0 THEN 1
                        ELSE 2
                    END,
                    CASE
                        WHEN last_seen IS NULL OR last_seen > ? THEN ''
                        ELSE last_seen
                    END DESC,
                    id
                    LIMIT ?
                    """, arguments: StatementArguments(arguments))
                let values = try rows.compactMap(entityValue)
                var entities: [String: JSONValue] = [:]
                var order: [String] = []
                for value in values {
                    guard case .object(let object) = value,
                          case .string(let id)? = object["id"] else { continue }
                    entities[id] = value
                    order.append(id)
                }
                let candidates = KnowledgeGraphStore(
                    entities: entities,
                    entityOrder: order
                )
                return .object([
                    // Both ranking stages share ONE clock, so a row can never be "fresh" to the prefilter and "future" to the reranker.
                    "results": .array(candidates.searchEntities(query, now: now))
                ])
            }
        }
    }

    /// Read one entity, its incident edges, and its neighbors in one bounded transaction. Unknown ids are explicit; unreadable SQLite propagates.
    public static func entityFromMemoryV2(
        memoryDir: URL,
        id: String
    ) async throws -> KnowledgeGraphEntityResult {
        try await withPreparedPool(
            memoryDir: memoryDir
        ) { pool in
            try await pool.read { db in
                try entityFromSQLite(db, id: id)
            }
        }
    }

    public static func contactEntityFromMemoryV2(memoryDir: URL, contactID: String) async throws -> String? {
        try await withPreparedPool(memoryDir: memoryDir) { pool in
            try await pool.read { db in
                try String.fetchOne(db, sql: """
                    SELECT id FROM kg_entities WHERE json_extract(metadata_json, '$.contact_id') = ?
                    ORDER BY mention_count DESC LIMIT 1
                    """, arguments: [contactID])
            }
        }
    }

    public static func entitiesFromMemoryV2(
        memoryDir: URL, ids: [String]
    ) async throws -> [String: JSONValue] {
        try await withPreparedPool(memoryDir: memoryDir) { pool in
            try await pool.read { db in
                var entities: [String: JSONValue] = [:]
                for id in ids {
                    guard case .found(.object(let envelope)) = try entityFromSQLite(db, id: id),
                          let entity = envelope["entity"], entity != .null else { continue }
                    entities[id] = entity
                }
                return entities
            }
        }
    }

    private static func entityFromSQLite(_ db: Database, id: String) throws -> KnowledgeGraphEntityResult {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT id, name, type, summary, aliases_json, mention_count,
                   first_seen, last_seen, provenance, metadata_json
            FROM kg_entities WHERE id = ?
            """, arguments: [id]),
            let entity = try entityValue(row) else {
            return .notFound
        }
        let edgeRows = try Row.fetchAll(db, sql: """
            SELECT r.from_id, r.to_id, r.type, r.weight,
                   r.mention_count, r.provenance, r.metadata_json
            FROM kg_relationships r
            JOIN kg_entities source ON source.id = r.from_id
            JOIN kg_entities target ON target.id = r.to_id
            WHERE r.from_id = ? OR r.to_id = ?
            ORDER BY r.from_id, r.to_id, r.type
            LIMIT ?
            """, arguments: [id, id, sqliteIncidentEdgeLimit + 1])
        guard edgeRows.count <= sqliteIncidentEdgeLimit else {
            throw KnowledgeGraphReadError.relationshipLimitExceeded(sqliteIncidentEdgeLimit)
        }
        let edges = try edgeRows.compactMap(edgeValue)
        let neighborRows = try Row.fetchAll(db, sql: """
            SELECT id, name, type, summary, aliases_json, mention_count,
                   first_seen, last_seen, provenance, metadata_json
            FROM kg_entities
            WHERE id IN (
                SELECT CASE WHEN r.from_id = ? THEN r.to_id ELSE r.from_id END
                FROM kg_relationships r
                JOIN kg_entities source ON source.id = r.from_id
                JOIN kg_entities target ON target.id = r.to_id
                WHERE r.from_id = ? OR r.to_id = ?
                ORDER BY r.from_id, r.to_id, r.type
                LIMIT ?
            )
            ORDER BY id
            LIMIT ?
            """, arguments: [
                id, id, id,
                sqliteIncidentEdgeLimit, sqliteIncidentEdgeLimit,
            ])
        var neighbors: [String: JSONValue] = [:]
        for value in try neighborRows.compactMap(entityValue) {
            guard case .object(let object) = value,
                  case .string(let neighborID)? = object["id"] else { continue }
            neighbors[neighborID] = value
        }
        return .found(.object([
            "entity": entity,
            "edges": .array(edges),
            "neighbors": .object(neighbors),
        ]))
    }

    static func overviewFromMemoryV2(memoryDir: URL, limit: Int, surface: String) async throws -> JSONValue {
        try await withPreparedPool(memoryDir: memoryDir) { pool in
            try await pool.read { db in
                let disclosure = try memoryDisclosure(db, surface: surface, personaID: nil)
                let rows = try Row.fetchCursor(db, sql: """
                    SELECT id, name, type, summary, aliases_json, mention_count,
                           first_seen, last_seen, provenance, metadata_json
                    FROM kg_entities ORDER BY mention_count DESC, id
                    """)
                var counts: [String: Int64] = [:]
                var top: [JSONValue] = []
                while let row = try rows.next() {
                    try Task.checkCancellation()
                    guard let entity = try entityValue(row), disclosure.permits(entity),
                          let type = entity.objectValue?["type"]?.stringValue else { continue }
                    counts[type, default: 0] += 1
                    if top.count < limit, let fields = entity.objectValue {
                        top.append(.object(fields.filter { ["id", "name", "type", "mention_count"].contains($0.key) }))
                    }
                }
                let kinds: [JSONValue] = counts.sorted { $0.key < $1.key }.map {
                    .object(["type": .string($0.key), "count": .int($0.value)])
                }
                return .object(["status": .string("ok"), "entity_kinds": .array(kinds), "results": .array(top)])
            }
        }
    }

    private static func memoryDisclosure(_ db: Database, surface: String, personaID: String?) throws -> KnowledgeGraphMemoryDisclosure {
        let records = try Row.fetchAll(db, sql: "SELECT \(MemoryStorage.memoryProjectionColumns) FROM memories")
            .map(MemoryStorage.decodeMemoryProjection).map(MemoryRecord.init(stored:))
        return KnowledgeGraphMemoryDisclosure(records: records, surface: surface, personaID: personaID)
    }

    public static func completeSnapshotFromMemoryV2(
        memoryDir: URL,
        maxPages: Int,
        surface: String? = nil,
        personaID: String? = nil
    ) async throws -> JSONValue {
        let pageLimit = max(1, maxPages)
        return try await withPreparedPool(
            memoryDir: memoryDir
        ) { pool in
            try await pool.read { db in
                // The audience decision and graph rows share this read transaction; a concurrent privacy edit cannot split them.
                let disclosure: KnowledgeGraphMemoryDisclosure?
                if let surface {
                    disclosure = try memoryDisclosure(db, surface: surface, personaID: personaID)
                } else {
                    disclosure = nil
                }
                let total = try Int.fetchOne(
                    db, sql: "SELECT COUNT(*) FROM kg_entities"
                ) ?? 0
                let (capacity, overflow) = pageLimit.multipliedReportingOverflow(by: sqlitePageSize)
                guard overflow || total <= capacity else {
                    throw KnowledgeGraphReadError.paginationLimitExceeded(pageLimit)
                }
                let relationshipTotal = try Int.fetchOne(
                    db, sql: "SELECT COUNT(*) FROM kg_relationships"
                ) ?? 0
                guard relationshipTotal <= sqliteCompleteSnapshotRelationshipLimit else {
                    throw KnowledgeGraphReadError.relationshipLimitExceeded(
                        sqliteCompleteSnapshotRelationshipLimit
                    )
                }
                let entities = try Row.fetchAll(db, sql: """
                    SELECT id, name, type, summary, aliases_json, mention_count,
                           first_seen, last_seen, provenance, metadata_json
                    FROM kg_entities ORDER BY id
                    """).compactMap(entityValue).filter { disclosure?.permits($0) ?? true }
                let entityIDs = Set(entities.compactMap { $0.objectValue?["id"]?.stringValue })
                let edges = try Row.fetchAll(db, sql: """
                    SELECT r.from_id, r.to_id, r.type, r.weight,
                           r.mention_count, r.provenance, r.metadata_json
                    FROM kg_relationships r
                    JOIN kg_entities source ON source.id = r.from_id
                    JOIN kg_entities target ON target.id = r.to_id
                    WHERE source.id != '' AND target.id != ''
                    ORDER BY r.from_id, r.to_id, r.type
                    """).compactMap(edgeValue).filter { value in
                        guard disclosure?.permits(value) ?? true,
                              let object = value.objectValue,
                              let from = object["from"]?.stringValue,
                              let to = object["to"]?.stringValue else { return false }
                        return entityIDs.contains(from) && entityIDs.contains(to)
                    }
                return .object([
                    "entities": .array(entities),
                    "edges": .array(edges),
                    "total_entities": .int(Int64(entities.count)),
                    "total_edges": .int(Int64(edges.count)),
                    "page": .int(0),
                ])
            }
        }
    }

    static func withPreparedPool<T: Sendable>(
        memoryDir: URL,
        operation: @Sendable (DatabasePool) async throws -> T
    ) async throws -> T {
        do {
            let pool = try await preparedPool(
                memoryDir: memoryDir
            )
            return try await operation(pool)
        } catch KnowledgeGraphPoolCache.PoolError.databaseMissing(let path) {
            throw KnowledgeGraphSQLiteLoadError.databaseMissing(path)
        } catch let error as KnowledgeGraphSQLiteLoadError {
            throw error
        } catch let error as KnowledgeGraphReadError {
            throw error
        } catch let error as ToolFailureError {
            throw error
        } catch {
            throw KnowledgeGraphSQLiteLoadError.unreadable(
                path: memoryDir.appendingPathComponent("memory.sqlite").path,
                detail: String(describing: error)
            )
        }
    }

    @concurrent private static func preparedPool(
        memoryDir: URL
    ) async throws -> DatabasePool {
        let sqlitePath = memoryDir.appendingPathComponent("memory.sqlite")
        let pool = try await KnowledgeGraphPoolCache.shared.pool(at: sqlitePath)
        let dataRoot = memoryDir.deletingLastPathComponent()
        if try MemoryPolicyGate.knowledgeGraphEnabled(dataRoot: dataRoot) {
            let indexer = try SwiftNativeKnowledgeGraphIndexer(memorySQLitePath: sqlitePath)
            try await indexer.reconcileMemoryIndexFingerprints()
        }
        return pool
    }

    private static func entityValue(_ row: Row) throws -> JSONValue? {
        let id: String = row["id"] ?? ""
        guard !id.isEmpty else { return nil }
        var object: [String: JSONValue] = ["id": .string(id)]
        if let value: String = row["name"] { object["name"] = .string(value) }
        if let value: String = row["type"] { object["type"] = .string(value) }
        if let value: String = row["summary"] { object["summary"] = .string(value) }
        if let encoded: String = row["aliases_json"] {
            let aliases = try JSONDecoder().decode([String].self, from: Data(encoded.utf8))
            object["aliases"] = .array(aliases.map(JSONValue.string))
        }
        if let value: Int64 = row["mention_count"] { object["mention_count"] = .int(value) }
        if let value: String = row["first_seen"] { object["first_seen"] = .string(value) }
        if let value: String = row["last_seen"] { object["last_seen"] = .string(value) }
        if let value: String = row["provenance"] { object["provenance"] = .string(value) }
        try mergeMetadata(row["metadata_json"], into: &object)
        return .object(object)
    }

    private static func edgeValue(_ row: Row) throws -> JSONValue? {
        let from: String = row["from_id"] ?? ""
        let to: String = row["to_id"] ?? ""
        let type: String = row["type"] ?? ""
        guard !from.isEmpty, !to.isEmpty, !type.isEmpty else { return nil }
        var object: [String: JSONValue] = [
            "from": .string(from),
            "to": .string(to),
            "type": .string(type),
        ]
        if let value: Double = row["weight"] { object["weight"] = .double(value) }
        if let value: Int64 = row["mention_count"] { object["mention_count"] = .int(value) }
        if let value: String = row["provenance"] { object["provenance"] = .string(value) }
        try mergeMetadata(row["metadata_json"], into: &object)
        return .object(object)
    }

    private static func mergeMetadata(_ encoded: String?, into object: inout [String: JSONValue]) throws {
        let metadata = try SwiftNativeKnowledgeGraphIndexer.metadataObject(encoded)
        for (key, value) in metadata where object[key] == nil {
            object[key] = value
        }
        // Presentation reads are bounded; audits read the complete SQLite citations directly rather than this display projection.
        if object["from"] != nil, case .array(let citations)? = object["studio_entry_ids"] {
            object["studio_entry_ids"] = .array(Array(citations.prefix(24)))
            object["studio_entry_count"] = .int(Int64(citations.count))
            object["studio_entry_ids_truncated"] = .bool(citations.count > 24)
        }
    }

}
