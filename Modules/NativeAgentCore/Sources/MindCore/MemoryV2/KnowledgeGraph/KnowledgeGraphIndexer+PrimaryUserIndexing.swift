import Foundation
import GRDB
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `KnowledgeGraphIndexer+PrimaryUserIndexing.swift` | `KnowledgeGraphIndexer`, `profileNames`, `primaryUserName`, `consolidatePrimaryUserEntities`, `removeUnreferencedPrimaryUserRole` |

extension KnowledgeGraphIndexer {
    static func primaryUserName(explicit: String?, saved: String?) -> String {
        if let explicit {
            return usableProfileName(explicit, rejecting: ["user", "the user"]) ?? "the user"
        }
        return saved ?? "the user"
    }

    public static func profileNames(profileURL: URL) throws -> (agent: String?, user: String?) {
        let data: Data
        do { data = try Data(contentsOf: profileURL) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return (nil, nil) }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MemoryStorageError.databaseUnavailable("""
                \(profileURL.path) is not a profile object; repair the saved identity before graph indexing or name expansion.
                """)
        }
        let profile = try PersonaCompiler.decodeProfile(raw: object)
        if let userName = profile.extras["userName"], userName.stringValue == nil {
            throw MemoryStorageError.databaseUnavailable("""
                \(profileURL.path): userName must be a string; repair the saved identity before graph indexing or name expansion.
                """)
        }
        func checkedName(_ raw: String?, key: String, rejecting: Set<String>) throws -> String? {
            guard let raw else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !rejecting.contains(trimmed.lowercased()) else { return nil }
            guard let name = usableProfileName(raw, rejecting: rejecting) else {
                throw MemoryStorageError.databaseUnavailable("""
                    \(profileURL.path): \(key) is not a usable saved name; repair its length or control characters before indexing.
                    """)
            }
            return name
        }
        return try (
            checkedName(profile.name, key: "name", rejecting: ["assistant", "the assistant", "agent", "the agent"]),
            checkedName(profile.extras["userName"]?.stringValue, key: "userName", rejecting: ["user", "the user"])
        )
    }

    private static func usableProfileName(_ raw: String?, rejecting: Set<String>) -> String? {
        guard let raw else { return nil }
        let trimmed = raw
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.count <= 80,
              !rejecting.contains(trimmed.lowercased()),
              trimmed.unicodeScalars.allSatisfy({
                  !CharacterSet.controlCharacters.contains($0)
              }) else {
            return nil
        }
        return trimmed
    }

    private static func primaryUserAliases(
        name: String,
        existingRows: [Row]
    ) throws -> [String] {
        var aliases: [String] = ["the user", "User"]
        for row in existingRows {
            if let existingName: String = row["name"] {
                aliases.append(existingName)
            }
            let raw: String? = row["aliases_json"]
            guard let raw else { continue }
            let decoded = try JSONDecoder().decode([String].self, from: Data(raw.utf8))
            aliases.append(contentsOf: decoded)
        }
        var seen: Set<String> = []
        return aliases.compactMap { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  trimmed.caseInsensitiveCompare(name) != .orderedSame else {
                return nil
            }
            let key = trimmed.lowercased()
            guard seen.insert(key).inserted else { return nil }
            return trimmed
        }
    }

    static func consolidatePrimaryUserEntities(
        _ db: Database,
        primaryUserName: String, rebuildEntityIDs: RebuildEntityIDs,
        mentions: Int, firstSeen: String, lastSeen: String
    ) throws -> (id: String, names: Set<String>) {
        let configuredLower = identityKey(primaryUserName)
        let rows = try Row.fetchAll(db, sql: """
            SELECT id, name, type, summary, aliases_json, mention_count,
                   first_seen, last_seen, provenance, metadata_json
            FROM kg_entities
            WHERE (
                lower(type) = 'person' AND id NOT GLOB '\(Self.memoryPersonIDPrefix)*'
                AND (
                    kg_identity(name) IN ('user', 'the user', ?)
                    OR json_extract(metadata_json, '$.role') = 'primary_user'
                )
            ) OR (
                lower(type) = 'concept'
                AND kg_identity(name) = ?
                AND json_extract(metadata_json, '$.indexer') LIKE 'swift-memory-kg-%'
            )
            ORDER BY mention_count DESC, last_seen DESC
            """, arguments: [configuredLower, configuredLower])
        let aliases = try primaryUserAliases(name: primaryUserName, existingRows: rows)
        let aliasJSON = String(decoding: try JSONEncoder().encode(aliases), as: UTF8.self)
        var names = Set(aliases.map { $0.lowercased() })
        names.insert(primaryUserName.lowercased())
        names.insert(MemoryDataProvenance.unnamedPerson)
        guard let first = rows.first else {
            let id = try entityIDForInsert(db, name: primaryUserName, type: "person", rebuildEntityIDs: rebuildEntityIDs)
            try db.execute(sql: """
                INSERT INTO kg_entities
                  (id, name, type, summary, aliases_json, mention_count,
                   first_seen, last_seen, provenance, metadata_json)
                VALUES (?, ?, 'person', ?, ?, ?, ?, ?, NULL, ?)
                """, arguments: [id, primaryUserName, "NativeAgent's primary user.", aliasJSON,
                                 mentions, firstSeen, lastSeen, metadataJSON(primaryUserMetadata())])
            return (id, names)
        }

        func role(_ row: Row) throws -> String? {
            let raw: String? = row["metadata_json"]
            guard case .string(let value)? = try metadataObject(raw)["role"] else {
                return nil
            }
            return value
        }
        func name(_ row: Row) -> String {
            let value: String? = row["name"]
            return value ?? ""
        }
        func type(_ row: Row) -> String {
            let value: String? = row["type"]
            return value ?? ""
        }

        let canonical = try rows.first(where: { try role($0) == "primary_user" })
            ?? rows.first(where: {
                type($0).lowercased() == "person"
                    && name($0).caseInsensitiveCompare(primaryUserName) == .orderedSame
            })
            ?? rows.first(where: { name($0).lowercased() == "the user" })
            ?? first
        let canonicalID: String = try canonical.decode(forColumn: "id")

        for row in rows {
            let duplicateID: String = try row.decode(forColumn: "id")
            guard duplicateID != canonicalID else { continue }
            let relationships = try Row.fetchAll(db, sql: """
                SELECT id, from_id, to_id, type, weight, mention_count,
                       provenance, metadata_json
                FROM kg_relationships
                WHERE from_id = ? OR to_id = ?
                """, arguments: [duplicateID, duplicateID])
            for relationship in relationships {
                let relationshipID: Int64 = try relationship.decode(forColumn: "id")
                let oldFrom: String = try relationship.decode(forColumn: "from_id")
                let oldTo: String = try relationship.decode(forColumn: "to_id")
                let newFrom = oldFrom == duplicateID ? canonicalID : oldFrom
                let newTo = oldTo == duplicateID ? canonicalID : oldTo
                if newFrom != newTo {
                    let relationshipType: String = try relationship.decode(forColumn: "type")
                    let weight: Double? = relationship["weight"]
                    let mentionCount: Int64 = try relationship.decode(Int64?.self, forColumn: "mention_count") ?? 0
                    let priorCount = try Int64.fetchOne(db, sql: """
                        SELECT COALESCE(mention_count, 0) FROM kg_relationships
                        WHERE from_id = ? AND to_id = ? AND type = ?
                        """, arguments: [newFrom, newTo, relationshipType]) ?? 0
                    let (combinedCount, overflow) = priorCount.addingReportingOverflow(mentionCount)
                    guard !overflow else {
                        throw MemoryStorageError.databaseUnavailable("kg_relationships mention_count overflow while merging row \(relationshipID)")
                    }
                    let provenance: String? = relationship["provenance"]
                    let metadataJSON: String? = relationship["metadata_json"]
                    try db.execute(sql: """
                        INSERT INTO kg_relationships
                          (from_id, to_id, type, weight, mention_count, provenance, metadata_json)
                        VALUES (?, ?, ?, ?, ?, ?, ?)
                        ON CONFLICT(from_id, to_id, type) DO UPDATE SET
                          weight = MAX(
                            COALESCE(kg_relationships.weight, 0),
                            COALESCE(excluded.weight, 0)
                          ),
                          mention_count = ?,
                          provenance = COALESCE(
                            kg_relationships.provenance,
                            excluded.provenance
                          ),
                          metadata_json = COALESCE(
                            kg_relationships.metadata_json,
                            excluded.metadata_json
                          )
                        """, arguments: [
                            newFrom, newTo, relationshipType, weight, mentionCount,
                            provenance, metadataJSON,
                            combinedCount,
                        ])
                }
                try db.execute(
                    sql: "DELETE FROM kg_relationships WHERE id = ?",
                    arguments: [relationshipID]
                )
            }
            try db.execute(
                sql: "DELETE FROM kg_entities WHERE id = ?",
                arguments: [duplicateID]
            )
        }

        let metadata = primaryUserMetadata(existing: try metadataObject(canonical["metadata_json"]))
        try db.execute(sql: """
            UPDATE kg_entities SET
              name = ?,
              type = 'person',
              summary = ?,
              aliases_json = ?,
              mention_count = ?,
              last_seen = MAX(COALESCE(last_seen, ''), ?),
              metadata_json = ?
            WHERE id = ?
            """, arguments: [
                primaryUserName,
                "NativeAgent's primary user.",
                aliasJSON, mentions, lastSeen,
                metadataJSON(metadata),
                canonicalID,
            ])
        return (canonicalID, names)
    }

    static func removeUnreferencedPrimaryUserRole(
        _ db: Database
    ) throws {
        let roleIDs = try String.fetchAll(db, sql: """
            SELECT id FROM kg_entities
            WHERE json_extract(metadata_json, '$.role') = 'primary_user'
              AND NOT EXISTS (
                SELECT 1 FROM kg_relationships
                WHERE from_id = kg_entities.id OR to_id = kg_entities.id
              )
            """)
        guard !roleIDs.isEmpty else { return }
        let placeholders = roleIDs.map { _ in "?" }.joined(separator: ", ")
        try db.execute(
            sql: "DELETE FROM kg_entities WHERE id IN (\(placeholders))",
            arguments: StatementArguments(roleIDs)
        )
    }

    private static func primaryUserMetadata(
        existing: [String: JSONValue] = [:]
    ) -> [String: JSONValue] {
        var metadata = existing
        for key in ["memory_id", "last_memory_id", "last_memory_source"] {
            metadata.removeValue(forKey: key)
        }
        metadata["role"] = .string("primary_user")
        metadata["indexer"] = .string(indexVersion)
        return metadata
    }
}
