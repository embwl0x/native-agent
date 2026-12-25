import Foundation
import NativeAgentShared
import GRDB
import NativeAgentCore
import PersistenceCore
// Blueprint: | `KnowledgeGraphIndexer.swift` | Indexes canonical memory facts and reconciles their graph projection |

public actor KnowledgeGraphIndexer {
    static let indexVersion = "swift-memory-kg-v5"
    static let memoryPersonIDPrefix = "memperson_"
    static let createdByKey = "created_by_indexer"

    let sqlitePath: URL
    private let explicitPrimaryUserName: String?
    private let primaryUserProfileURL: URL

    public init(memorySQLitePath: URL, primaryUserName: String? = nil) throws {
        try FileManager.default.createDirectory(
            at: memorySQLitePath.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        self.sqlitePath = memorySQLitePath
        self.explicitPrimaryUserName = primaryUserName
        self.primaryUserProfileURL = memorySQLitePath.deletingLastPathComponent()
            .appendingPathComponent("profile.json")
    }

    static func identityKey(_ name: String) -> String {
        name.lowercased().precomposedStringWithCanonicalMapping
    }

    struct ExtractionIdentity: Sendable {
        let primaryUserName: String
        let knownPeople: [String]
        let knownAgents: [String: String]
        let contactIDs: [String: String]
        let fingerprint: String
    }

    func resolvedExtractionIdentity() throws -> ExtractionIdentity {
        try Self.resolvedExtractionIdentity(sqlitePath: sqlitePath, profileURL: primaryUserProfileURL,
                                            explicitPrimaryUserName: explicitPrimaryUserName)
    }

    static func resolvedExtractionIdentity(sqlitePath: URL, profileURL: URL,
                                           explicitPrimaryUserName: String?) throws -> ExtractionIdentity {
        let profileNames = try Self.profileNames(profileURL: profileURL)
        let resolved = Self.primaryUserName(explicit: explicitPrimaryUserName, saved: profileNames.user)
        let agent = profileNames.agent
        var people: [String] = []
        if !resolved.isEmpty, resolved.lowercased() != "the user" { people.append(resolved) }
        if let agent, !people.contains(where: { $0.lowercased() == agent.lowercased() }) {
            people.append(agent)
        }
        let peersURL = sqlitePath.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("agents/peers.json")
        let contacts = try Self.contactNames(peersURL: peersURL, taken: Set(people.map { $0.lowercased() }))
        var agents = contacts.names
        for person in people { agents[person.lowercased()] = nil }
        let fields: [String?] = [profileNames.agent, profileNames.user, explicitPrimaryUserName,
                      agents.keys.sorted().map { $0 + "=" + (agents[$0] ?? "") }.joined(separator: ";"),
                      contacts.ids.keys.sorted().map { $0 + "=" + (contacts.ids[$0] ?? "") }.joined(separator: ";")]
        let fingerprint = SHA256Hex.of(utf8: fields.map { field in
            field.map { "\($0.utf8.count):\($0)" } ?? "unset"
        }.joined(separator: "|"))
        return ExtractionIdentity(primaryUserName: resolved, knownPeople: people, knownAgents: agents, contactIDs: contacts.ids,
                                  fingerprint: fingerprint)
    }

    func pool() async throws -> DatabasePool {
        try await KnowledgeGraphPoolCache.shared.pool(at: sqlitePath)
    }

    static func indexActiveFact(
        _ db: Database,
        fact: KnowledgeGraphMemoryFact,
        contentHash: String,
        now: String,
        extracted: [KnowledgeGraphExtractedEntity],
        user: (id: String, names: Set<String>),
        contactIDs: [String: String],
        rebuildEntityIDs: RebuildEntityIDs
    ) throws {
        let indexedAt = now, now = fact.createdAt.isEmpty ? now : fact.createdAt
        let userID = user.id
        let memoryID = fact.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let factID = try upsertMemoryFactEntity(db, memoryID: memoryID, now: now, fact: fact)
        try upsertRelationship(
            db,
            fromID: userID,
            toID: factID,
            type: factRelationshipType(fact),
            now: now,
            fact: fact
        )

        if !extracted.isEmpty {
            var entityIDs: [String] = []
            entityIDs.reserveCapacity(extracted.count)
            for entity in extracted {
                let entityID = try upsertEntity(
                    db,
                    name: entity.name,
                    type: entity.type,
                    summary: entity.summary,
                    aliases: entity.aliases,
                    contactID: entity.type == "agent" ? contactIDs[entity.name.lowercased()] : nil,
                    now: now,
                    fact: fact,
                    primaryUserID: userID,
                    rebuildEntityIDs: rebuildEntityIDs
                )
                if entityID != userID && entityID != factID {
                    entityIDs.append(entityID)
                }
            }

            let personEdge = user.names.isDisjoint(with: fact.tellers) ? "in_memory_about" : "in_memory_from"
            for entityID in entityIDs {
                try upsertRelationship(
                    db,
                    fromID: userID,
                    toID: entityID,
                    type: personEdge,
                    now: now,
                    fact: fact
                )
                try upsertRelationship(
                    db,
                    fromID: factID,
                    toID: entityID,
                    type: "mentions",
                    now: now,
                    fact: fact
                )
            }
        }

        try db.cachedStatement(sql: """
            INSERT INTO kg_memory_index (memory_id, content_hash, indexed_at, index_version)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(memory_id) DO UPDATE SET
              content_hash = excluded.content_hash,
              indexed_at = excluded.indexed_at,
              index_version = excluded.index_version
            """).execute(arguments: [memoryID, contentHash, indexedAt, indexVersion])
    }

    private static func upsertMemoryFactEntity(
        _ db: Database,
        memoryID: String,
        now: String,
        fact: KnowledgeGraphMemoryFact
    ) throws -> String {
        let id = memoryFactEntityID(for: memoryID)
        let kind = fact.kind
        let compact = compactWhitespace(fact.content)
        let title = clip(compact, limit: 96)
        let summary = clip(compact, limit: 700)
        var metadata: [String: JSONValue] = [
            "memory_id": .string(memoryID),
            "last_memory_id": .string(memoryID),
            "indexer": .string(indexVersion),
            createdByKey: .string(indexVersion),
            "fact_kind": .string(kind),
        ]
        if let source = fact.source { metadata["last_memory_source"] = .string(source) }

        if let row = try Row.fetchOne(db.cachedStatement(sql: "SELECT mention_count FROM kg_entities WHERE id = ?"), arguments: [id]) {
            let count: Int64? = try row.decode(forColumn: "mention_count")
            let (nextCount, overflow) = (count ?? 0).addingReportingOverflow(1)
            guard !overflow else {
                throw MemoryStorageError.databaseUnavailable("kg_entities mention_count overflow for row \(id)")
            }
            try db.cachedStatement(sql: """
                UPDATE kg_entities SET
                  name = ?,
                  type = 'fact',
                  summary = ?,
                  mention_count = ?,
                  last_seen = MAX(COALESCE(last_seen, ''), ?),
                  first_seen = MIN(COALESCE(NULLIF(first_seen, ''), ?), ?),
                  metadata_json = ?
                WHERE id = ?
                """).execute(arguments: [title, summary, nextCount, now, now, now, metadataJSON(metadata), id])
            return id
        }

        try db.cachedStatement(sql: """
            INSERT INTO kg_entities
              (id, name, type, summary, aliases_json, mention_count,
               first_seen, last_seen, provenance, metadata_json)
            VALUES (?, ?, 'fact', ?, ?, ?, ?, ?, ?, ?)
            """).execute(arguments: [
                id, title, summary, "[]", 1, now, now,
                "memory-fact",
                metadataJSON(metadata),
            ])
        return id
    }

    public nonisolated static func memoryFactEntityID(for memoryID: String) -> String {
        "memfact_" + String(SHA256Hex.of(utf8: memoryID).prefix(16))
    }

    private static func factRelationshipType(_ fact: KnowledgeGraphMemoryFact) -> String {
        switch fact.kind.lowercased() {
        case "preference": return "prefers"
        case "identity", "user_fact", "attribute": return "describes"
        case "relationship": return "relationship"
        case "goal": return "wants"
        case "decision": return "decided"
        case "schedule": return "scheduled_for"
        case "project", "operational", "milestone": return "tracks"
        default: return "remembers"
        }
    }

    private static func compactWhitespace(_ text: String) -> String {
        text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func upsertEntity(
        _ db: Database,
        name: String,
        type: String,
        summary: String,
        aliases: [String],
        contactID: String? = nil,
        now: String,
        fact: KnowledgeGraphMemoryFact,
        primaryUserID: String,
        rebuildEntityIDs: RebuildEntityIDs
    ) throws -> String {
        let scopedID = aliases.isEmpty ? nil : memoryPersonIDPrefix + String(SHA256Hex.of(utf8: fact.id).prefix(16))
        let savedID = rebuildEntityIDs.byKey[.init(name: name, type: type)]
        let candidates = savedID == nil ? "" : "id IN (:savedID, :primaryUserID) AND "
        if scopedID == nil, let row = try Row.fetchOne(db.cachedStatement(sql: """
            SELECT id, metadata_json, mention_count FROM kg_entities
            WHERE \(candidates)(id = :savedID
               OR (id NOT GLOB '\(Self.memoryPersonIDPrefix)*'
                   AND kg_identity(name) = kg_identity(:name) AND lower(type) = lower(:type)))
            ORDER BY (:savedID IS NOT NULL AND id = :primaryUserID) DESC,
                     mention_count DESC, last_seen DESC
            LIMIT 1
            """), arguments: ["savedID": savedID, "primaryUserID": primaryUserID, "name": name, "type": type]) {
            let id: String = try row.decode(forColumn: "id")
            var metadata = try metadataObject(row.decode(forColumn: "metadata_json"))
            if metadata["role"]?.stringValue == "primary_user" { return id }
            let count: Int64? = try row.decode(forColumn: "mention_count")
            let (nextCount, overflow) = (count ?? 0).addingReportingOverflow(1)
            guard !overflow else {
                throw MemoryStorageError.databaseUnavailable("kg_entities mention_count overflow for row \(id)")
            }
            metadata["last_memory_id"] = .string(fact.id)
            if let source = fact.source { metadata["last_memory_source"] = .string(source) }
            metadata["indexer"] = .string(indexVersion)
            metadata["contact_id"] = contactID.map(JSONValue.string)
            try db.cachedStatement(sql: """
                UPDATE kg_entities SET
                  mention_count = ?,
                  last_seen = MAX(COALESCE(last_seen, ''), ?),
                  first_seen = MIN(COALESCE(NULLIF(first_seen, ''), ?), ?),
                  summary = ?,
                  metadata_json = ?
                WHERE id = ?
                """).execute(arguments: [nextCount, now, now, now, summary, metadataJSON(metadata), id])
            return id
        }

        let id = try scopedID ?? entityIDForInsert(db, name: name, type: type, rebuildEntityIDs: rebuildEntityIDs)
        var metadata: [String: JSONValue] = [
            "last_memory_id": .string(fact.id),
            "last_memory_source": fact.source.map(JSONValue.string) ?? .null,
            "indexer": .string(indexVersion),
            createdByKey: .string(indexVersion),
        ]
        if let contactID { metadata["contact_id"] = .string(contactID) }
        try db.cachedStatement(sql: """
            INSERT INTO kg_entities
              (id, name, type, summary, aliases_json, mention_count,
               first_seen, last_seen, provenance, metadata_json)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """).execute(arguments: [
                id, name, type, summary, String(decoding: try JSONEncoder().encode(aliases), as: UTF8.self), 1, now, now,
                type == "concept" ? "default-concept" : nil,
                metadataJSON(metadata),
            ])
        return id
    }

    private static func upsertRelationship(
        _ db: Database,
        fromID: String,
        toID: String,
        type: String,
        now: String,
        fact: KnowledgeGraphMemoryFact
    ) throws {
        guard fromID != toID else { return }
        if let row = try Row.fetchOne(db.cachedStatement(sql: """
            SELECT id, weight, metadata_json, mention_count FROM kg_relationships
            WHERE from_id = ? AND to_id = ? AND type = ?
            LIMIT 1
            """), arguments: [fromID, toID, type]) {
            let id: Int64 = try row.decode(forColumn: "id")
            let count: Int64? = try row.decode(forColumn: "mention_count")
            let (nextCount, overflow) = (count ?? 0).addingReportingOverflow(1)
            guard !overflow else {
                throw MemoryStorageError.databaseUnavailable("kg_relationships mention_count overflow for row \(id)")
            }
            let oldWeight: Double = row["weight"] ?? 0.5
            var metadata = try metadataObject(row["metadata_json"])
            metadata["first_seen"] = .string(min(metadata["first_seen"]?.stringValue ?? now, now))
            metadata["last_seen"] = .string(max(metadata["last_seen"]?.stringValue ?? now, now))
            metadata["last_memory_id"] = .string(fact.id)
            metadata["indexer"] = .string(indexVersion)
            try db.cachedStatement(sql: """
                UPDATE kg_relationships SET
                  weight = ?,
                  mention_count = ?,
                  provenance = COALESCE(provenance, ?),
                  metadata_json = ?
                WHERE id = ?
                """).execute(arguments: [
                    min(1.0, oldWeight + 0.05),
                    nextCount,
                    structuralRelationTypes.contains(type) ? "default-mentions" : nil,
                    metadataJSON(metadata),
                    id,
                ])
            return
        }

        let metadata: [String: JSONValue] = [
            "first_seen": .string(now),
            "last_seen": .string(now),
            "last_memory_id": .string(fact.id),
            "indexer": .string(indexVersion),
        ]
        try db.cachedStatement(sql: """
            INSERT INTO kg_relationships
              (from_id, to_id, type, weight, mention_count, provenance, metadata_json)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """).execute(arguments: [
                fromID, toID, type, 0.5, 1,
                structuralRelationTypes.contains(type) ? "default-mentions" : nil,
                metadataJSON(metadata),
            ])
    }

    static func entityIDForInsert(
        _ db: Database, name: String, type: String, rebuildEntityIDs: RebuildEntityIDs
    ) throws -> String {
        if let id = rebuildEntityIDs.byKey[.init(name: name, type: type)] { return id }
        while true {
            let id = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
            if rebuildEntityIDs.reserved.contains(id) { continue }
            let exists = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM kg_entities WHERE id = ?", arguments: [id]) ?? 0
            if exists == 0 { return id }
        }
    }

    static func metadataObject(_ raw: String?) throws -> [String: JSONValue] {
        guard let raw else { return [:] }
        guard case .object(let obj) = try JSONValue.parse(Data(raw.utf8)) else {
            throw MemoryStorageError.databaseUnavailable("Knowledge graph metadata_json is not an object; repair the row before reading or changing it.")
        }
        return obj
    }

    static func metadataJSON(_ metadata: [String: JSONValue]) throws -> String? {
        guard !metadata.isEmpty else { return nil }
        let data = try JSONValue.object(metadata).serializedData(pretty: false)
        return String(decoding: data, as: UTF8.self)
    }

    static func factFingerprint(_ fact: KnowledgeGraphMemoryFact, identity: ExtractionIdentity) -> String {
        let fields: [String] = [indexVersion, "canonical-profile-hub-declared-kind-language-person-spellings-contact-link-seen-from-memory-v7", identity.fingerprint,
                      fact.kind, fact.validFrom ?? "", fact.validTo ?? "", fact.content, "tellers:" + fact.tellers.joined(separator: "\n")] + fact.spellings
        return SHA256Hex.of(utf8: fields.map { "\($0.utf8.count):\($0)" }.joined())
    }

    static func clip(_ text: String, limit: Int) -> String {
        if text.count <= limit { return text }
        let idx = text.index(text.startIndex, offsetBy: limit)
        return String(text[..<idx]).trimmingCharacters(in: .whitespacesAndNewlines)
    }


}
