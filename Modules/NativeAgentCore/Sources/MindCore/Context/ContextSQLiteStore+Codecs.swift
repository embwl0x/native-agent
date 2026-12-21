import CryptoKit
import Foundation
import GRDB
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ContextSQLiteStore+Codecs.swift` | Context row and vector codecs, exact usable retained embeddings |

extension ContextSQLiteStore {
    struct PersistedAtomPayload: Codable {
        let id: ContextAtomID
        let sourceID: ContextSourceID
        let kind: ContextAtomKind
        let headingPath: [String]
        let sourceRange: ContextSourceRange
        let sourceHash: String
        let authority: ContextAuthority
        let confidence: Double
        let freshness: ContextFreshness
        let privacy: ContextPrivacy
        let permittedSurfaces: Set<ContextSurface>
        let injectionPolicy: ContextInjectionPolicy
        let contentRole: ContextContentRole
        let entities: [ContextEntity]
        let memoryRoots: [MemoryRoot]?
        let triggers: [String]
        let activation: Double
        let recentUsefulness: Double
        let decayState: Double

        init(atom: ContextAtomDraft) {
            id = atom.id
            sourceID = atom.sourceID
            kind = atom.kind
            headingPath = atom.headingPath
            sourceRange = atom.sourceRange
            sourceHash = atom.sourceHash
            authority = atom.authority
            confidence = atom.confidence
            freshness = atom.freshness
            privacy = atom.privacy
            permittedSurfaces = atom.permittedSurfaces
            injectionPolicy = atom.injectionPolicy
            contentRole = atom.contentRole
            entities = atom.entities
            memoryRoots = atom.memoryRoots
            triggers = atom.triggers
            activation = atom.activation
            recentUsefulness = atom.recentUsefulness
            decayState = atom.decayState
        }
    }

    static func decodeSource(_ row: Row) throws -> ContextStoredSource {
        guard let descriptorJSON: String = row["descriptor_json"],
              let sourceHash: String = row["source_hash"],
              let healthRaw: String = row["health"],
              let health = ContextSourceHealth(rawValue: healthRaw),
              let validFrom: Int64 = row["valid_from_generation"] else {
            throw ContextFlowStoreError.malformedStoredValue("source")
        }
        let descriptor: ContextSourceDescriptor = try decodeJSON(descriptorJSON)
        let validTo: Int64? = row["valid_to_generation"]
        let lastError: String? = row["last_error"]
        return ContextStoredSource(
            descriptor: descriptor,
            sourceHash: sourceHash,
            health: health,
            lastError: lastError,
            validFromGeneration: validFrom,
            validToGeneration: validTo
        )
    }

    static func decodeAtom(_ row: Row) throws -> ContextStoredAtom {
        guard let versionKey: String = row["version_key"],
              let body: String = row["body"],
              let payloadJSON: String = row["payload_json"],
              let validFrom: Int64 = row["valid_from_generation"] else {
            throw ContextFlowStoreError.malformedStoredValue("atom")
        }
        let payload: PersistedAtomPayload = try decodeJSON(payloadJSON)
        let summary: String? = row["summary"]
        let validTo: Int64? = row["valid_to_generation"]
        let modelFingerprint: String? = row["model_fingerprint"]
        let dimensions: Int? = row["dimensions"]
        let vectorData: Data? = row["vector"]
        let embedding: ContextEmbedding?
        if let modelFingerprint, let dimensions, let vectorData {
            let values = try decodeVector(vectorData, expectedCount: dimensions)
            embedding = ContextEmbedding(modelFingerprint: modelFingerprint, values: values)
        } else {
            embedding = nil
        }
        let draft = ContextAtomDraft(
            id: payload.id,
            sourceID: payload.sourceID,
            kind: payload.kind,
            headingPath: payload.headingPath,
            sourceRange: payload.sourceRange,
            sourceHash: payload.sourceHash,
            body: body,
            deterministicSummary: summary,
            authority: payload.authority,
            confidence: payload.confidence,
            freshness: payload.freshness,
            privacy: payload.privacy,
            permittedSurfaces: payload.permittedSurfaces,
            injectionPolicy: payload.injectionPolicy,
            contentRole: payload.contentRole,
            entities: payload.entities,
            memoryRoots: payload.memoryRoots,
            triggers: payload.triggers,
            activation: payload.activation,
            recentUsefulness: payload.recentUsefulness,
            decayState: payload.decayState,
            embedding: embedding
        )
        return ContextStoredAtom(
            versionKey: versionKey,
            draft: draft,
            validFromGeneration: validFrom,
            validToGeneration: validTo
        )
    }

    static func decodeFeedbackEvent(_ row: Row) throws -> ContextFeedbackEvent? {
        guard let id: String = row["id"],
              let atomIDsJSON: String = row["atom_ids_json"],
              let signalJSON: String = row["signal_json"],
              let timeBucket: Int64 = row["time_bucket"],
              let evidenceIDsJSON: String = row["evidence_ids_json"] else {
            throw ContextFlowStoreError.malformedStoredValue("feedback_event")
        }
        if let named = try JSONSerialization.jsonObject(with: Data(signalJSON.utf8)) as? [String: Any], named.count == 1,
           let name = named.keys.first, !["selection", "expansion", "correction"].contains(name) {
            return nil
        }
        return ContextFeedbackEvent(
            id: id,
            atomIDs: try decodeJSON(atomIDsJSON),
            signal: try decodeJSON(signalJSON),
            timeBucket: timeBucket,
            evidenceIDs: try decodeJSON(evidenceIDsJSON),
            sessionID: try row.decode(forColumn: "session_id"),
            historyMessageFingerprint: try row.decode(forColumn: "history_message_fingerprint")
        )
    }

    static func encodeJSON<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private static func decodeJSON<T: Decodable>(_ string: String) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return try decoder.decode(T.self, from: Data(string.utf8))
    }

    static func encodeVector(_ values: [Float]) -> Data {
        values.withUnsafeBufferPointer { unsafe Data(buffer: $0) }
    }

    package func retainedEmbeddings(for wanted: [ContextAtomID: (source: ContextSourceID, body: String)],
                                    owner: String, epoch: String, dimensions: Int) async throws
        -> [ContextAtomID: ContextEmbedding] {
        try Task.checkCancellation()
        guard !wanted.isEmpty else { return [:] }
        let requests = try Self.encodeJSON(wanted.map { [$0.key.rawValue, $0.value.source.rawValue, $0.value.body] })
        return try await dbPool.read { db in
            let rows = try Row.fetchCursor(db, sql: """
                SELECT a.atom_id, e.vector
                FROM json_each(?) AS w
                CROSS JOIN context_atom_versions AS a ON a.rowid = (
                    SELECT rowid FROM context_atom_versions
                    WHERE atom_id = json_extract(w.value, '$[0]')
                    ORDER BY valid_from_generation DESC LIMIT 1
                )
                CROSS JOIN context_source_versions AS s ON s.source_id = a.source_id
                    AND s.valid_from_generation = a.valid_from_generation AND s.valid_to_generation = a.valid_to_generation
                CROSS JOIN context_embeddings AS e ON e.atom_version_key = a.version_key
                WHERE a.valid_to_generation IS NOT NULL
                  AND a.source_id = json_extract(w.value, '$[1]')
                  AND a.body = json_extract(w.value, '$[2]') COLLATE BINARY
                  AND s.health = 'healthy' AND json_extract(s.descriptor_json, '$.owner') = ?
                  AND e.model_fingerprint = ? AND e.dimensions = ?
                """, arguments: [requests, owner, epoch, dimensions])
            var found: [ContextAtomID: ContextEmbedding] = [:]
            while let row = try rows.next() {
                try Task.checkCancellation()
                let id = try ContextAtomID(rawValue: row.decode(forColumn: "atom_id"))
                guard let values = try? Self.decodeVector(row.decode(forColumn: "vector"), expectedCount: dimensions),
                      (try? VectorMath.requireUsable(values, dimensions: dimensions)) != nil else { continue }
                found[id] = ContextEmbedding(modelFingerprint: epoch, values: values)
            }
            try Task.checkCancellation()
            return found
        }
    }

    private static func decodeVector(_ data: Data, expectedCount: Int) throws -> [Float] {
        guard expectedCount >= 0,
              data.count % MemoryLayout<Float>.stride == 0,
              expectedCount == data.count / MemoryLayout<Float>.stride else {
            throw ContextFlowStoreError.malformedStoredValue("embedding")
        }
        var values = [Float](repeating: 0, count: expectedCount)
        _ = values.withUnsafeMutableBytes { destination in
            unsafe data.copyBytes(to: destination)
        }
        return values
    }
}
