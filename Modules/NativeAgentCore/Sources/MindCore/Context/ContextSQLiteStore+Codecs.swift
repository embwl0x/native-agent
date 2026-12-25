import CryptoKit
import Foundation
import GRDB
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ContextSQLiteStore+Codecs.swift` | Context row codecs and retained embeddings; a damaged vector is said and left to be made again |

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
        let permittedSurfaces: [ContextSurface]
        let injectionPolicy: ContextInjectionPolicy
        let contentRole: ContextContentRole
        let entities: [ContextEntity]
        let memoryRoots: [MemoryRoot]?
        let triggers: [String]
        let heard: String?
        let personSpellings: [String]?
        let activation: Double
        let recentUsefulness: Double
        let decayState: Double
        let passages: [ContextPassage]?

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
            permittedSurfaces = atom.permittedSurfaces.sorted()
            injectionPolicy = atom.injectionPolicy
            contentRole = atom.contentRole
            entities = atom.entities
            memoryRoots = atom.memoryRoots
            triggers = atom.triggers
            heard = atom.heard
            personSpellings = atom.personSpellings
            activation = atom.activation
            recentUsefulness = atom.recentUsefulness
            decayState = atom.decayState
            passages = atom.passages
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
        let embedding: ContextEmbedding? = if let modelFingerprint, let dimensions, let vectorData {
            VectorMath.saved(vectorData, dimensions: dimensions).map { ContextEmbedding(modelFingerprint: modelFingerprint, values: $0) }
        } else { nil }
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
            permittedSurfaces: Set(payload.permittedSurfaces),
            injectionPolicy: payload.injectionPolicy,
            contentRole: payload.contentRole,
            entities: payload.entities,
            memoryRoots: payload.memoryRoots,
            triggers: payload.triggers,
            heard: payload.heard,
            personSpellings: payload.personSpellings,
            activation: payload.activation,
            recentUsefulness: payload.recentUsefulness,
            decayState: payload.decayState,
            embedding: embedding,
            passages: payload.passages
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
              let at: Double = row["created_at"],
              let timeBucket: Int64 = row["time_bucket"],
              let evidenceIDsJSON: String = row["evidence_ids_json"] else {
            throw ContextFlowStoreError.malformedStoredValue("feedback_event")
        }
        if let named = try JSONSerialization.jsonObject(with: Data(signalJSON.utf8)) as? [String: Any], named.count == 1,
           let name = named.keys.first, !["expansion", "correction"].contains(name) {
            return nil
        }
        return ContextFeedbackEvent(
            id: id,
            atomIDs: try decodeJSON(atomIDsJSON),
            signal: try decodeJSON(signalJSON),
            at: Date(timeIntervalSince1970: at),
            timeBucket: timeBucket,
            evidenceIDs: try decodeJSON(evidenceIDsJSON)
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
}
