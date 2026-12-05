import Foundation
import NativeAgentShared
import GRDB
import PersistenceCore
// Blueprint: | `SwiftNativeKnowledgeGraphIndexer+CanonicalRebuild.swift` | `SwiftNativeKnowledgeGraphIndexer`, `rebuildMemoryDerivedGraphFromCanonicalStore`, `reconcileMemoryIndexFingerprints` |

extension SwiftNativeKnowledgeGraphIndexer {
    struct RebuildEntityIDs {
        struct Key: Hashable {
            let name: [UInt8]
            let type: [UInt8]

            init(name: String, type: String) {
                self.name = Self.sqliteLowercase(name)
                self.type = Self.sqliteLowercase(type)
            }

            private static func sqliteLowercase(_ value: String) -> [UInt8] {
                value.utf8.map { (65...90).contains($0) ? $0 + 32 : $0 }
            }
        }

        var byKey: [Key: String] = [:]
        var reserved: Set<String> = []
    }

    /// Rebuild MemoryV2-owned rows and snapshot canonical memories under one SQLite write lock so concurrent writes cannot fall between snapshot and indexing.
    /// Preserve independently owned entities; when production is off, retire owned rows without rederiving them using one checked mode.
    public func rebuildMemoryDerivedGraphFromCanonicalStore(
        producing: Bool = true
    ) async throws {
        try await rebuildMemoryDerivedGraphFromCanonicalStore(
            producing: producing, identity: resolvedExtractionIdentity())
    }

    func rebuildMemoryDerivedGraphFromCanonicalStore(
        producing: Bool, identity: ExtractionIdentity
    ) async throws {
        let dbPool = try await pool()
        try await dbPool.write { db in
            // A cold write awaiting admission (MemoryV2's `admission_pending`) is not a fact until its vector lands; its landing re-indexes it.
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, content, source, status, created_at, updated_at,
                       metadata_json, valid_from, valid_to
                FROM memories
                WHERE status = 'active'
                  AND TRIM(COALESCE(content, '')) <> ''
                  AND lower(COALESCE(NULLIF(TRIM(lifecycle), ''), 'confirmed'))
                        NOT IN \(MemoryLifecycle.recallExcludedSQL)
                  AND json_extract(metadata_json, '$.admission_pending') IS NOT 1
                ORDER BY id ASC
                """)
            let scanTime = Date()
            let facts = try (producing ? rows : []).compactMap { try KnowledgeGraphMemoryFact(row: $0, at: scanTime) }

            let ownedIndexerPlaceholders = Self.ownedIndexerVersions
                .map { _ in "?" }
                .joined(separator: ", ")
            // Clear memory-derived summaries on foreign-owned entities before surviving facts rederive them, including when production is off.
            try db.execute(sql: """
                UPDATE kg_entities SET summary = NULL,
                    metadata_json = json_remove(metadata_json,
                        '$.last_memory_id', '$.last_memory_source', '$.embedding_text', '$.indexer', '$.contact_id')
                WHERE json_extract(metadata_json, '$.indexer') IN (\(ownedIndexerPlaceholders))
                  AND json_extract(metadata_json, '$.\(Self.createdByKey)') IS NULL
                """, arguments: StatementArguments(Self.ownedIndexerVersions))
            let provenanceSubquery = """
                SELECT id FROM kg_entities
                WHERE json_extract(metadata_json, '$.\(Self.createdByKey)')
                      IN (\(ownedIndexerPlaceholders))
                """
            var rebuildEntityIDs = RebuildEntityIDs()
            if !facts.isEmpty {
                let ownedEntities = try Row.fetchAll(db, sql: """
                    SELECT id, name, type FROM kg_entities
                    WHERE id IN (\(provenanceSubquery))
                      AND NOT (type = 'fact' AND substr(id, 1, 8) = 'memfact_')
                    ORDER BY json_extract(metadata_json, '$.role') IS 'primary_user' DESC,
                             mention_count DESC, last_seen DESC, id
                    """, arguments: StatementArguments(Self.ownedIndexerVersions))
                for row in ownedEntities {
                    let id = try row.decode(String.self, forColumn: "id")
                    let key = RebuildEntityIDs.Key(
                        name: try row.decode(String.self, forColumn: "name"),
                        type: try row.decode(String.self, forColumn: "type")
                    )
                    rebuildEntityIDs.byKey[key] = rebuildEntityIDs.byKey[key] ?? id
                    rebuildEntityIDs.reserved.insert(id)
                }
            }
            try db.execute(
                sql: """
                    DELETE FROM kg_relationships
                    WHERE from_id IN (\(provenanceSubquery))
                       OR to_id IN (\(provenanceSubquery))
                       OR json_extract(metadata_json, '$.indexer')
                          IN (\(ownedIndexerPlaceholders))
                    """,
                arguments: StatementArguments(
                    Self.ownedIndexerVersions
                        + Self.ownedIndexerVersions
                        + Self.ownedIndexerVersions
                )
            )
            try db.execute(
                sql: """
                    DELETE FROM kg_entities
                    WHERE json_extract(metadata_json, '$.\(Self.createdByKey)')
                          IN (\(ownedIndexerPlaceholders))
                    """,
                arguments: StatementArguments(Self.ownedIndexerVersions)
            )
            try db.execute(sql: "DELETE FROM kg_memory_index")

            let now = NativeTimestampFormat.fractionalZulu(Date())
            if facts.isEmpty {
                try Self.removeUnreferencedPrimaryUserRole(db)
            } else {
                try Self.consolidatePrimaryUserEntities(
                    db,
                    primaryUserName: identity.primaryUserName
                )
            }
            try db.execute(sql: """
                DELETE FROM kg_relationships
                WHERE from_id NOT IN (SELECT id FROM kg_entities)
                   OR to_id NOT IN (SELECT id FROM kg_entities)
                """)
            try db.execute(sql: """
                UPDATE kg_entities SET mention_count = 0
                WHERE COALESCE(json_extract(metadata_json, '$.role'), '') = 'primary_user'
                """)
            // Every fact's stated aliases meet before any fact is indexed, so one entity is one node whichever name a fact uses.
            let contents = facts.map { $0.content.trimmingCharacters(in: .whitespacesAndNewlines) }
            let extracted = Self.extractCorpus(contents, knownPeople: identity.knownPeople, knownAgents: identity.knownAgents)
            for (index, fact) in facts.enumerated() {
                let memoryID = fact.id.trimmingCharacters(in: .whitespacesAndNewlines)
                let content = contents[index]
                let contentHash = Self.factFingerprint(fact, content: content, identity: identity)
                try Self.indexActiveFact(
                    db,
                    fact: fact,
                    memoryID: memoryID,
                    content: content,
                    contentHash: contentHash,
                    now: now,
                    extracted: extracted[index],
                    primaryUserName: identity.primaryUserName,
                    contactIDs: identity.contactIDs,
                    rebuildEntityIDs: rebuildEntityIDs
                )
            }
        }
        dbPool.invalidateReadOnlyConnections()
    }

    /// Check the complete canonical fingerprint set, including existing rows. Drift rebuilds under the canonical write lock so stale derived claims are removed
    /// as well as missing ones restored.
    public func reconcileMemoryIndexFingerprints() async throws {
        let identity = try resolvedExtractionIdentity()
        let dbPool = try await pool()
        let drift = try await dbPool.read { db in try Self.contextIndexDrift(in: db, identity: identity) }
        guard drift else { return }
        try await rebuildMemoryDerivedGraphFromCanonicalStore(producing: true, identity: identity)
    }

    static func contextIndexDrift(in db: Database, identity: ExtractionIdentity) throws -> Bool {
        let rows = try Row.fetchAll(db, sql: """
            SELECT m.id, m.content, m.source, m.status, m.created_at,
                   m.updated_at, m.metadata_json, m.valid_from, m.valid_to, i.content_hash
            FROM memories m LEFT JOIN kg_memory_index i ON i.memory_id = m.id
            WHERE m.status = 'active'
              AND TRIM(COALESCE(m.content, '')) <> ''
              AND lower(COALESCE(NULLIF(TRIM(m.lifecycle), ''), 'confirmed'))
                    NOT IN \(MemoryLifecycle.recallExcludedSQL)
              AND json_extract(m.metadata_json, '$.admission_pending') IS NOT 1
            ORDER BY m.id
            """)
        let scanTime = Date()
        let facts = try rows.compactMap { row -> (fact: KnowledgeGraphMemoryFact, hash: String?)? in
            guard let fact = try KnowledgeGraphMemoryFact(row: row, at: scanTime) else { return nil }
            return (fact, try row.decode(String?.self, forColumn: "content_hash"))
        }
        let indexCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM kg_memory_index") ?? 0
        if indexCount != facts.count { return true }
        return facts.contains { fact, hash in
            hash != Self.factFingerprint(
                fact, content: fact.content.trimmingCharacters(in: .whitespacesAndNewlines), identity: identity
            )
        }
    }

    private static let ownedIndexerVersions = [indexVersion]

}
