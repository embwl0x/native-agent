import Foundation
import NativeAgentShared
import GRDB
import PersistenceCore
// Blueprint: | `KnowledgeGraphIndexer+CanonicalRebuild.swift` | `KnowledgeGraphIndexer`, `rebuildMemoryDerivedGraphFromCanonicalStore`, `reconcileMemoryIndexFingerprints` |

extension KnowledgeGraphIndexer {
    struct RebuildEntityIDs {
        struct Key: Hashable {
            let name: String
            let type: String

            init(name: String, type: String) {
                self.name = KnowledgeGraphIndexer.identityKey(name)
                self.type = type.lowercased()
            }
        }

        var byKey: [Key: String] = [:]
        var reserved: Set<String> = []
    }

    func rebuildMemoryDerivedGraphFromCanonicalStore(producing: Bool) async throws {
        let identity: ExtractionIdentity? = if producing { try resolvedExtractionIdentity() } else { nil }
        try await rebuildMemoryDerivedGraphFromCanonicalStore(identity: identity)
    }

    private func rebuildMemoryDerivedGraphFromCanonicalStore(identity: ExtractionIdentity?) async throws {
        let dbPool = try await pool()
        try await dbPool.write { db in
            var facts: [KnowledgeGraphMemoryFact] = []
            if identity != nil {
                let rows = try Row.fetchCursor(db, sql: KnowledgeGraphMemoryFact.query())
                let scanTime = Date()
                while let row = try rows.next() {
                    if let fact = try KnowledgeGraphMemoryFact(row: row, at: scanTime) { facts.append(fact) }
                }
            }

            try db.execute(sql: """
                UPDATE kg_entities SET summary = NULL,
                    metadata_json = json_remove(metadata_json,
                        '$.last_memory_id', '$.last_memory_source', '$.embedding_text', '$.indexer', '$.contact_id')
                WHERE json_extract(metadata_json, '$.indexer') = ?
                  AND json_extract(metadata_json, '$.\(Self.createdByKey)') IS NULL
                """, arguments: [Self.indexVersion])
            let provenanceSubquery = """
                SELECT id FROM kg_entities
                WHERE json_extract(metadata_json, '$.\(Self.createdByKey)') = ?
                """
            var rebuildEntityIDs = RebuildEntityIDs()
            if !facts.isEmpty {
                let ownedEntities = try Row.fetchCursor(db, sql: """
                    SELECT id, name, type FROM kg_entities
                    WHERE id IN (\(provenanceSubquery))
                      AND id NOT GLOB '\(Self.memoryPersonIDPrefix)*'
                      AND NOT (type = 'fact' AND substr(id, 1, 8) = 'memfact_')
                    ORDER BY json_extract(metadata_json, '$.role') IS 'primary_user' DESC,
                             mention_count DESC, last_seen DESC, id
                    """, arguments: [Self.indexVersion])
                while let row = try ownedEntities.next() {
                    let id = try row.decode(String.self, forColumn: "id")
                    let key = RebuildEntityIDs.Key(
                        name: try row.decode(String.self, forColumn: "name"),
                        type: try row.decode(String.self, forColumn: "type")
                    )
                    rebuildEntityIDs.byKey[key] = rebuildEntityIDs.byKey[key] ?? id
                    rebuildEntityIDs.reserved.insert(id)
                }
            }
            try db.execute(sql: """
                DELETE FROM kg_relationships
                WHERE from_id IN (\(provenanceSubquery))
                   OR to_id IN (\(provenanceSubquery))
                   OR json_extract(metadata_json, '$.indexer') = ?
                """, arguments: [Self.indexVersion, Self.indexVersion, Self.indexVersion])
            try db.execute(sql: """
                DELETE FROM kg_entities WHERE json_extract(metadata_json, '$.\(Self.createdByKey)') = ?
                """, arguments: [Self.indexVersion])
            try db.execute(sql: "DELETE FROM kg_memory_index")

            let now = NativeTimestampFormat.fractionalZulu(Date())
            let user: (id: String, names: Set<String>)?
            if let identity, let first = facts.first {
                let lastSeen = facts.reduce("") { max($0, $1.createdAt.isEmpty ? now : $1.createdAt) }
                user = try Self.consolidatePrimaryUserEntities(
                    db, primaryUserName: identity.primaryUserName, rebuildEntityIDs: rebuildEntityIDs,
                    mentions: facts.count, firstSeen: first.createdAt.isEmpty ? now : first.createdAt, lastSeen: lastSeen)
            } else {
                user = nil
                try Self.removeUnreferencedPrimaryUserRole(db)
                try db.execute(sql: """
                    UPDATE kg_entities SET mention_count = 0 WHERE json_extract(metadata_json, '$.role') = 'primary_user'
                    """)
            }
            try db.execute(sql: """
                DELETE FROM kg_relationships
                WHERE from_id NOT IN (SELECT id FROM kg_entities)
                   OR to_id NOT IN (SELECT id FROM kg_entities)
                """)
            guard let identity, let user else { return }
            let matchers = Self.nameMatchers(people: identity.knownPeople, agents: identity.knownAgents)
            for fact in facts {
                try Self.indexActiveFact(
                    db, fact: fact, contentHash: Self.factFingerprint(fact, identity: identity), now: now,
                    extracted: Self.namesIn(fact.content, spellings: fact.spellings, knownPeople: identity.knownPeople,
                                            knownAgents: identity.knownAgents, matchers: matchers),
                    user: user,
                    contactIDs: identity.contactIDs,
                    rebuildEntityIDs: rebuildEntityIDs
                )
            }
        }
        dbPool.invalidateReadOnlyConnections()
    }

    public func reconcileMemoryIndexFingerprints() async throws {
        let identity = try resolvedExtractionIdentity()
        let dbPool = try await pool()
        let drift = try await dbPool.read { db in try Self.contextIndexDrift(in: db, identity: identity) }
        guard drift else { return }
        try await rebuildMemoryDerivedGraphFromCanonicalStore(identity: identity)
    }

    static func contextIndexDrift(in db: Database, identity: ExtractionIdentity) throws -> Bool {
        let rows = try Row.fetchCursor(db, sql: KnowledgeGraphMemoryFact.query(checkingIndex: true))
        let scanTime = Date()
        var count = 0
        while let row = try rows.next() {
            guard let fact = try KnowledgeGraphMemoryFact(row: row, at: scanTime) else { continue }
            guard let hash = try row.decode(String?.self, forColumn: "content_hash"),
                  hash == Self.factFingerprint(fact, identity: identity) else { return true }
            count += 1
        }
        return try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM kg_memory_index") != count
    }
}
