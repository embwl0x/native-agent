import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `StoredMemory.swift` | Canonical stored memory row with temporal and vector evidence |

public struct StoredMemory: Sendable {
    public var id: String
    public var content: String
    public var personaId: String
    public var source: String?
    public var confidence: Double
    public var createdAt: String
    public var updatedAt: String
    public var embedding: [Float]?
    public var embeddingEpoch: String?
    public var status: String
    public var lifecycle: String
    /// Truth interval, validated on write. A passed validTo excludes the row from current recall, disclosure and USER.md while retaining history.
    public var validFrom: String?
    public var validTo: String?
    public var observedAt: String?
    public var evidence: JSONValue?
    public var metadata: JSONValue?
    /// `recordRecallHits` atomically counts access; `metadata.recall_count` counts merge evidence. Capacity retention uses access recency; disuse alone never
    /// archives a row.
    public var useCount: Int64
    public var lastUsedAt: String?

    public init(
        id: String = UUID().uuidString,
        content: String,
        personaId: String = MemoryV2Defaults.personaID,
        source: String? = nil,
        confidence: Double = 1.0,
        createdAt: String = NativeTimestampFormat.fractionalZulu(Date()),
        updatedAt: String? = nil,
        embedding: [Float]? = nil,
        embeddingEpoch: String? = nil,
        status: String = "active",
        lifecycle: String = MemoryLifecycle.confirmed,
        validFrom: String? = nil,
        validTo: String? = nil,
        observedAt: String? = nil,
        evidence: JSONValue? = nil,
        metadata: JSONValue? = nil,
        useCount: Int64 = 0,
        lastUsedAt: String? = nil
    ) {
        self.id = id
        self.content = content
        self.personaId = personaId
        self.source = source
        self.confidence = confidence
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.embedding = embedding
        self.embeddingEpoch = embeddingEpoch
        self.status = status
        self.lifecycle = MemoryLifecycle.normalized(lifecycle)
        self.validFrom = validFrom
        self.validTo = validTo
        self.observedAt = observedAt
        self.evidence = evidence
        self.metadata = metadata
        self.useCount = useCount
        self.lastUsedAt = lastUsedAt
    }
}
