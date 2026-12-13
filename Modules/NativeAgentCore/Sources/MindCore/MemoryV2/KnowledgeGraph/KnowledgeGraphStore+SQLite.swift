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
    public static let sqliteSearchCandidateLimit = 2_000
    public static let sqliteSearchQueryMaximumBytes = 4 * 1_024
    public static let sqliteSearchQueryMaximumTokens = 32
    public static let sqliteIncidentEdgeLimit = 2_000
    public static let sqliteCompleteSnapshotRelationshipLimit = 100_000

    package static func graphSeenDate(_ timestamp: String) -> Date? {
        NativeTimestampFormat.parseISO8601InstantOrUTCDay(timestamp)
    }

    static func filteredEntitiesFromMemoryV2(memoryDir: URL, surface: String, limit: Int,
        matching: @escaping @Sendable (JSONValue) -> Bool) async throws -> JSONValue {
        let scanLimit = 500 * sqlitePageSize
        return try await withPreparedPool(memoryDir: memoryDir) { pool in
            try await pool.read { db in
                let disclosure = try memoryDisclosure(db, surface: surface, personaID: nil)
                let rows = try Row.fetchCursor(db, sql: """
                    SELECT id, name, type, summary, aliases_json, mention_count,
                           first_seen, last_seen, provenance, metadata_json
                    FROM kg_entities ORDER BY id LIMIT ?
                    """, arguments: [scanLimit + 1])
                var results: [JSONValue] = []
                var scanned = 0
                while results.count <= limit, let row = try rows.next() {
                    try Task.checkCancellation()
                    guard scanned < scanLimit else {
                        return .object(["status": .string("partial"), "results": .array(Array(results.prefix(limit))),
                            "reason": .string("The graph scan reached its \(scanLimit)-entity limit, so more entities may match.")])
                    }
                    scanned += 1
                    if let entity = try entityValue(row), matching(entity), disclosure.permits(entity) { results.append(entity) }
                }
                return .object(["status": .string("ok"), "results": .array(Array(results.prefix(limit))),
                                "results_has_more": .bool(results.count > limit)])
            }
        }
    }

    public static func pageFromMemoryV2(
        memoryDir: URL,
        page: Int
    ) async throws -> JSONValue {
        let clampedPage = max(0, page)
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

    @concurrent public static func searchFromMemoryV2(
        memoryDir: URL,
        query: String,
        surface: String,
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
                let disclosure = try memoryDisclosure(db, surface: surface, personaID: nil)
                let recency = DatabaseFunction("kg_candidate_seen", argumentCount: 1, pure: true) { args -> Double? in
                    guard let seen = String.fromDatabaseValue(args[0]).flatMap(graphSeenDate), seen <= now else { return nil }
                    return seen.timeIntervalSince1970
                }
                db.add(function: recency)
                defer { db.remove(function: recency) }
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
                arguments.append(qLower)
                arguments.append(qLower)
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
                    kg_candidate_seen(last_seen) DESC,
                    id
                    LIMIT ?
                    """, arguments: StatementArguments(arguments))
                let values = try rows.compactMap(entityValue)
                var entities: [String: JSONValue] = [:]
                var order: [String] = []
                for value in values where disclosure.permits(value) {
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
                    "results": .array(candidates.searchEntities(query, now: now))
                ])
            }
        }
    }

    public static func entityFromMemoryV2(
        memoryDir: URL,
        id: String,
        surface: String
    ) async throws -> KnowledgeGraphEntityResult {
        try await withPreparedPool(
            memoryDir: memoryDir
        ) { pool in
            try await pool.read { db in
                let disclosure = try memoryDisclosure(db, surface: surface, personaID: nil)
                return try entityFromSQLite(db, id: id, disclosure: disclosure)
            }
        }
    }

    public static func contactEntityFromMemoryV2(memoryDir: URL, contactID: String) async throws -> String? {
        try await withPreparedPool(memoryDir: memoryDir) { pool in
            try await pool.read { db in
                try String.fetchOne(db, sql: """
                    SELECT id FROM kg_entities WHERE json_extract(metadata_json, '$.contact_id') = ?
                    ORDER BY kg_mention_count(mention_count) DESC LIMIT 1
                    """, arguments: [contactID])
            }
        }
    }

    public static func entitiesFromMemoryV2(
        memoryDir: URL, ids: [String], surface: String
    ) async throws -> [String: JSONValue] {
        try await withPreparedPool(memoryDir: memoryDir) { pool in
            try await pool.read { db in
                let disclosure = try memoryDisclosure(db, surface: surface, personaID: nil)
                var entities: [String: JSONValue] = [:]
                for id in ids {
                    guard case .found(.object(let envelope)) = try entityFromSQLite(db, id: id, disclosure: disclosure),
                          let entity = envelope["entity"], entity != .null else { continue }
                    entities[id] = entity
                }
                return entities
            }
        }
    }

    private static func entityFromSQLite(_ db: Database, id: String, disclosure: KnowledgeGraphMemoryDisclosure) throws
        -> KnowledgeGraphEntityResult {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT id, name, type, summary, aliases_json, mention_count,
                   first_seen, last_seen, provenance, metadata_json
            FROM kg_entities WHERE id = ?
            """, arguments: [id]),
              let entity = try entityValue(row), disclosure.permits(entity) else { return .notFound }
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
        for value in try neighborRows.compactMap(entityValue) where disclosure.permits(value) {
            guard case .object(let object) = value,
                  case .string(let neighborID)? = object["id"] else { continue }
            neighbors[neighborID] = value
        }
        let edges = try edgeRows.compactMap(edgeValue).filter { value in
            guard disclosure.permits(value), let fields = value.objectValue,
                  let from = fields["from"]?.stringValue, let to = fields["to"]?.stringValue else { return false }
            return (from == id || neighbors[from] != nil) && (to == id || neighbors[to] != nil)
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
                    FROM kg_entities ORDER BY kg_mention_count(mention_count) DESC, id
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
                return .object(["status": .string("ok"), "entity_kinds": .array(kinds), "results": .array(top),
                                "results_total": .int(counts.values.reduce(0, +))])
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
            let indexer = try KnowledgeGraphIndexer(memorySQLitePath: sqlitePath)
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
        if let value: String = row["provenance"] { object["provenance"] = .string(value) }
        try mergeMetadata(row["metadata_json"], into: &object)
        object["mention_count"] = (row["mention_count"] as DatabaseValue).graphMentionCount.map(JSONValue.int)
        object["first_seen"] = checkedGraphStamp(row["first_seen"])
        object["last_seen"] = checkedGraphStamp(row["last_seen"])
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
        if let value: String = row["provenance"] { object["provenance"] = .string(value) }
        try mergeMetadata(row["metadata_json"], into: &object)
        object["mention_count"] = (row["mention_count"] as DatabaseValue).graphMentionCount.map(JSONValue.int)
        object["first_seen"] = checkedGraphStamp(object["first_seen"]?.stringValue)
        object["last_seen"] = checkedGraphStamp(object["last_seen"]?.stringValue)
        return .object(object)
    }

    private static func checkedGraphStamp(_ stamp: String?) -> JSONValue? {
        guard let stamp, graphSeenDate(stamp) != nil else { return nil }
        return .string(stamp)
    }

    private static func mergeMetadata(_ encoded: String?, into object: inout [String: JSONValue]) throws {
        let metadata = try KnowledgeGraphIndexer.metadataObject(encoded)
        for (key, value) in metadata where object[key] == nil {
            object[key] = value
        }
        if object["from"] != nil, case .array(let citations)? = object["studio_entry_ids"] {
            object["studio_entry_ids"] = .array(Array(citations.prefix(24)))
            object["studio_entry_count"] = .int(Int64(citations.count))
            object["studio_entry_ids_truncated"] = .bool(citations.count > 24)
        }
    }

}
