import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ContextAtomDraft.swift` | Draft context atom shape, embeddings and source provenance |

public struct ContextEmbedding: Codable, Equatable, Sendable {
    public let modelFingerprint: String
    public let values: [Float]

    public init(modelFingerprint: String, values: [Float]) {
        self.modelFingerprint = modelFingerprint
        self.values = values
    }
}

public struct ContextAtomDraft: Codable, Equatable, Sendable {
    public let id: ContextAtomID
    public let sourceID: ContextSourceID
    public let kind: ContextAtomKind
    public let headingPath: [String]
    public let sourceRange: ContextSourceRange
    public let sourceHash: String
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
    public let activation: Double
    public let recentUsefulness: Double
    public let decayState: Double
    public let embedding: ContextEmbedding?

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
        activation: Double = 0,
        recentUsefulness: Double = 0,
        decayState: Double = 1,
        embedding: ContextEmbedding? = nil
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
        self.activation = min(1, max(0, activation))
        self.recentUsefulness = min(1, max(0, recentUsefulness))
        self.decayState = min(1, max(0, decayState))
        self.embedding = embedding
    }
}
