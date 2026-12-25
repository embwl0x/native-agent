import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ContextAtomDraft.swift` | Draft context atom shape, embeddings, the passages of a text longer than the model sees, source provenance, and the hash of everything a draft says |

public struct ContextEmbedding: Codable, Equatable, Sendable {
    public let modelFingerprint: String
    public let values: [Float]

    public init(modelFingerprint: String, values: [Float]) {
        self.modelFingerprint = modelFingerprint
        self.values = values
    }
}

public struct ContextPassage: Codable, Equatable, Sendable {
    public let text: String
    public let embedding: ContextEmbedding

    public init(text: String, embedding: ContextEmbedding) {
        self.text = text
        self.embedding = embedding
    }
}

public struct ContextAtomDraft: Codable, Equatable, Sendable {
    public let id: ContextAtomID
    public let sourceID: ContextSourceID
    public let kind: ContextAtomKind
    public let headingPath: [String]
    public let sourceRange: ContextSourceRange
    public private(set) var sourceHash: String
    public let body: String
    public let deterministicSummary: String?
    public let authority: ContextAuthority
    public let confidence: Double
    public let freshness: ContextFreshness
    public let privacy: ContextPrivacy
    public let permittedSurfaces: Set<ContextSurface>
    public let injectionPolicy: ContextInjectionPolicy
    public let contentRole: ContextContentRole
    public let entities: [ContextEntity]
    public let memoryRoots: [MemoryRoot]?
    public let triggers: [String]
    public let heard: String?
    public let personSpellings: [String]?
    public let activation: Double
    public let recentUsefulness: Double
    public let decayState: Double
    public private(set) var embedding: ContextEmbedding?
    public private(set) var passages: [ContextPassage]?

    public init(
        id: ContextAtomID,
        sourceID: ContextSourceID,
        kind: ContextAtomKind,
        headingPath: [String],
        sourceRange: ContextSourceRange,
        sourceHash: String,
        body: String,
        deterministicSummary: String? = nil,
        authority: ContextAuthority,
        confidence: Double,
        freshness: ContextFreshness,
        privacy: ContextPrivacy,
        permittedSurfaces: Set<ContextSurface>,
        injectionPolicy: ContextInjectionPolicy,
        contentRole: ContextContentRole,
        entities: [ContextEntity] = [],
        memoryRoots: [MemoryRoot]? = nil,
        triggers: [String] = [],
        heard: String? = nil,
        personSpellings: [String]? = nil,
        activation: Double = 0,
        recentUsefulness: Double = 0,
        decayState: Double = 1,
        embedding: ContextEmbedding? = nil,
        passages: [ContextPassage]? = nil
    ) {
        self.id = id
        self.sourceID = sourceID
        self.kind = kind
        self.headingPath = headingPath
        self.sourceRange = sourceRange
        self.sourceHash = sourceHash
        self.body = body
        self.deterministicSummary = deterministicSummary
        self.authority = authority
        self.confidence = min(1, max(0, confidence))
        self.freshness = freshness
        self.privacy = privacy
        self.permittedSurfaces = permittedSurfaces
        self.injectionPolicy = injectionPolicy
        self.contentRole = contentRole
        self.entities = entities
        self.memoryRoots = memoryRoots
        self.triggers = triggers
        self.heard = heard
        self.personSpellings = personSpellings
        self.activation = min(1, max(0, activation))
        self.recentUsefulness = min(1, max(0, recentUsefulness))
        self.decayState = min(1, max(0, decayState))
        self.embedding = embedding
        self.passages = passages
    }

    package func sealed(embedding: ContextEmbedding?, passages: [ContextPassage]?) throws -> Self {
        var sealed = self
        sealed.sourceHash = ContextStableID.digest(parts: [
            body, deterministicSummary ?? "", try ContextSQLiteStore.encodeJSON(ContextSQLiteStore.PersistedAtomPayload(atom: self)),
        ])
        sealed.embedding = embedding
        sealed.passages = passages
        return sealed
    }
}
