import Foundation
import GRDB
import PersistenceCore
// Blueprint: | `SwiftNativeKnowledgeGraphIndexer+GC.swift` | Explicit/approved orphan collection retaining source provenance and the primary-user role hub |

public struct KnowledgeGraphGCCandidate: Sendable, Equatable {
    public var id: String
    public var name: String
    public var type: String
    public var mentionCount: Int

    public init(id: String, name: String, type: String, mentionCount: Int) {
        self.id = id
        self.name = name
        self.type = type
        self.mentionCount = mentionCount
    }
}

public struct KnowledgeGraphGCReport: Sendable, Equatable {
    public var candidates: [KnowledgeGraphGCCandidate]
    public var applied: Bool
    public var candidateSetDiverged: Bool
    public var entitiesDeleted: Int
    public var edgesDeleted: Int
}

extension SwiftNativeKnowledgeGraphIndexer {

    /// Preview reads canonical facts without mutation; apply rechecks reviewed IDs and removes candidates, incident/dangling edges and stale index rows in one
    /// write transaction.
    public func collectGarbage(
        apply: Bool = false,
        expectedCandidateIDs: Set<String>? = nil
    ) async throws -> KnowledgeGraphGCReport {
        let dbPool = try await pool()
        let identity = try resolvedExtractionIdentity()
        let primaryUserName = identity.primaryUserName
        let knownPeople = identity.knownPeople
        let knownAgents = identity.knownAgents
        if !apply {
            return try await dbPool.read { db in
                let scan = try Self.scanForOrphans(
                    db, knownPeople: knownPeople, knownAgents: knownAgents, primaryUserName: primaryUserName
                )
                return KnowledgeGraphGCReport(
                    candidates: scan.candidates,
                    applied: false,
                    candidateSetDiverged: false,
                    entitiesDeleted: 0,
                    edgesDeleted: 0
                )
            }
        }

        return try await dbPool.write { db in
            let scan = try Self.scanForOrphans(
                db, knownPeople: knownPeople, knownAgents: knownAgents, primaryUserName: primaryUserName
            )
            if let expectedCandidateIDs,
               Set(scan.candidates.map(\.id)) != expectedCandidateIDs {
                return KnowledgeGraphGCReport(
                    candidates: scan.candidates,
                    applied: false,
                    candidateSetDiverged: true,
                    entitiesDeleted: 0,
                    edgesDeleted: 0
                )
            }
            var edgesDeleted = 0
            for chunk in Self.gcChunks(scan.invalidFingerprintIDs) {
                let qs = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                try db.execute(sql: "UPDATE kg_memory_index SET content_hash = '' WHERE memory_id IN (\(qs))",
                               arguments: StatementArguments(chunk))
            }
            for chunk in Self.gcChunks(scan.staleIndexIDs) {
                let qs = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                try db.execute(
                    sql: "DELETE FROM kg_memory_index WHERE memory_id IN (\(qs))",
                    arguments: StatementArguments(chunk)
                )
            }
            let orphanIDs = scan.candidates.map { $0.id }
            for chunk in Self.gcChunks(orphanIDs) {
                let qs = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                try db.execute(
                    sql: "DELETE FROM kg_relationships WHERE from_id IN (\(qs)) OR to_id IN (\(qs))",
                    arguments: StatementArguments(chunk + chunk)
                )
                edgesDeleted += db.changesCount
                try db.execute(
                    sql: "DELETE FROM kg_entities WHERE id IN (\(qs))",
                    arguments: StatementArguments(chunk)
                )
            }
            try db.execute(sql: """
                DELETE FROM kg_relationships
                WHERE from_id NOT IN (SELECT id FROM kg_entities)
                   OR to_id NOT IN (SELECT id FROM kg_entities)
                """)
            edgesDeleted += db.changesCount
            return KnowledgeGraphGCReport(
                candidates: scan.candidates,
                applied: true,
                candidateSetDiverged: false,
                entitiesDeleted: orphanIDs.count,
                edgesDeleted: edgesDeleted
            )
        }
    }

    private struct OrphanScan {
        var candidates: [KnowledgeGraphGCCandidate]
        var staleIndexIDs: [String]
        var invalidFingerprintIDs: [String]
    }

    private static func scanForOrphans(
        _ db: Database,
        knownPeople: [String],
        knownAgents: [String: String],
        primaryUserName: String
    ) throws -> OrphanScan {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT id, content, valid_from, valid_to
                FROM memories
                WHERE status = 'active'
                  AND TRIM(COALESCE(content, '')) <> ''
                  AND lower(COALESCE(NULLIF(TRIM(lifecycle), ''), 'confirmed'))
                        NOT IN \(MemoryLifecycle.recallExcludedSQL)
                  AND json_extract(metadata_json, '$.admission_pending') IS NOT 1
                """
        )
        let scanTime = Date()
        var temporallyExcluded = Set<String>()
        let support = try rows.compactMap { row -> (id: String, content: String)? in
            let id = try row.decode(String.self, forColumn: "id").trimmingCharacters(in: .whitespacesAndNewlines)
            guard try KnowledgeGraphMemoryFact.isTemporallyEligible(id: id, validFrom: row.decode(String?.self, forColumn: "valid_from"),
                validTo: row.decode(String?.self, forColumn: "valid_to"), at: scanTime) else {
                temporallyExcluded.insert(id)
                return nil
            }
            let content = try row.decode(String.self, forColumn: "content").trimmingCharacters(in: .whitespacesAndNewlines)
            return content.isEmpty ? nil : (id, content)
        }
        let liveIDs = Set(support.map(\.id).filter { !$0.isEmpty })
        // Support uses the indexer's exact extractor and known-person vocabulary.
        var liveKeys = Set<String>()
        for entities in Self.extractCorpus(support.map { $0.content }, knownPeople: knownPeople, knownAgents: knownAgents) {
            for entity in entities {
                liveKeys.insert("\(entity.type.lowercased())|\(entity.name.lowercased())")
            }
        }
        if !support.isEmpty { liveKeys.insert("person|\(primaryUserName.lowercased())") }

        let idxRows = try Row.fetchAll(
            db, sql: "SELECT memory_id FROM kg_memory_index"
        )
        let staleIndexIDs = idxRows.compactMap { r -> String? in
            let mid: String = r["memory_id"] ?? ""
            return mid.isEmpty || liveIDs.contains(mid) ? nil : mid
        }

        let entityRows = try Row.fetchAll(db, sql: """
            SELECT id, name, type, mention_count, metadata_json FROM kg_entities
            """)
        var candidates: [KnowledgeGraphGCCandidate] = []
        for r in entityRows {
            let id: String = r["id"] ?? ""
            let name: String = r["name"] ?? ""
            let type: String = r["type"] ?? ""
            guard !id.isEmpty else { continue }
            let meta = try Self.metadataObject(r["metadata_json"])
            // Always protect the primary-user role hub, even if its creation metadata changes.
            if case .string(let role)? = meta["role"], role == "primary_user" {
                continue
            }
            guard meta[createdByKey] != nil else { continue }
            guard case .string(let lastID)? = meta["last_memory_id"],
                  !lastID.isEmpty else { continue }
            if liveIDs.contains(lastID) { continue }
            if liveKeys.contains("\(type.lowercased())|\(name.lowercased())") { continue }
            let mentions: Int = {
                if let mc: Int64 = r["mention_count"] { return Int(mc) }
                return 0
            }()
            candidates.append(KnowledgeGraphGCCandidate(
                id: id, name: name, type: type, mentionCount: mentions
            ))
        }
        return OrphanScan(
            candidates: candidates,
            staleIndexIDs: staleIndexIDs.filter { !temporallyExcluded.contains($0) },
            invalidFingerprintIDs: staleIndexIDs.filter(temporallyExcluded.contains)
        )
    }

    private static func gcChunks(_ ids: [String], size: Int = 500) -> [[String]] {
        guard !ids.isEmpty else { return [] }
        return stride(from: 0, to: ids.count, by: size).map {
            Array(ids[$0..<min($0 + size, ids.count)])
        }
    }

}
