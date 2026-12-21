import PersistenceCore
// Blueprint: | `MemoryPatch.swift` | Canonical memory mutation fields and metadata merge |

public struct MemoryPatch: Sendable {
    public var content: String?
    public var source: String?
    public var confidence: Double?
    public var embedding: [Float]?
    public var embeddingEpoch: String?
    public var status: String?
    public var lifecycle: String?
    public var validFrom: String?
    public var validTo: String?
    public var observedAt: String?
    public var evidence: JSONValue?
    public var metadata: JSONValue?
    public var metadataMerge: [String: JSONValue]?
    public var restating: [MemoryRoot.Telling]?
    var contextTopics: JSONValue?

    public init(
        content: String? = nil,
        source: String? = nil,
        confidence: Double? = nil,
        embedding: [Float]? = nil,
        embeddingEpoch: String? = nil,
        status: String? = nil,
        lifecycle: String? = nil,
        validFrom: String? = nil,
        validTo: String? = nil,
        observedAt: String? = nil,
        evidence: JSONValue? = nil,
        metadata: JSONValue? = nil,
        metadataMerge: [String: JSONValue]? = nil
    ) {
        self.content = content
        self.source = source
        self.confidence = confidence
        self.embedding = embedding
        self.embeddingEpoch = embeddingEpoch
        self.status = status
        self.lifecycle = lifecycle
        self.validFrom = validFrom
        self.validTo = validTo
        self.observedAt = observedAt
        self.evidence = evidence
        self.metadata = metadata
        self.metadataMerge = metadataMerge
    }
}
