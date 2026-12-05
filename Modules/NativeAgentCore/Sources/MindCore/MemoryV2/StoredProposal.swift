import Foundation
import PersistenceCore
import NativeAgentShared
// Blueprint: | `StoredProposal.swift` | Stored memory proposal and resolution evidence |

public struct StoredProposal: Sendable {
    public var id: String
    public var content: String
    public var personaId: String
    public var source: String?
    public var stagedAt: String
    public var status: String
    public var resolvedAt: String?
    public var rejectionReason: String?
    public var embedding: [Float]?
    public var embeddingEpoch: String?
    public var metadata: JSONValue?

    public init(
        id: String = UUID().uuidString,
        content: String,
        personaId: String = MemoryV2Defaults.personaID,
        source: String? = nil,
        stagedAt: String = NativeTimestampFormat.fractionalZulu(Date()),
        status: String = "pending",
        resolvedAt: String? = nil,
        rejectionReason: String? = nil,
        embedding: [Float]? = nil,
        embeddingEpoch: String? = nil,
        metadata: JSONValue? = nil
    ) {
        self.id = id
        self.content = content
        self.personaId = personaId
        self.source = source
        self.stagedAt = stagedAt
        self.status = status
        self.resolvedAt = resolvedAt
        self.rejectionReason = rejectionReason
        self.embedding = embedding
        self.embeddingEpoch = embeddingEpoch
        self.metadata = metadata
    }
}
