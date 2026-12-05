import NativeAgentShared
import Foundation
// Blueprint: | `MemoryEmbeddingEpochState.swift` | Embedding corpus rows, staged vectors and activation state |

public enum MemoryEmbeddingCorpusKind: String, Sendable, Codable, CaseIterable {
    case memory
    case proposal
    case tombstone
}

public struct MemoryEmbeddingCorpusRow: Sendable, Equatable {
    public let kind: MemoryEmbeddingCorpusKind
    public let id: String
    public let content: String
    /// Use exact UTF-8 SHA-256 for derived candidates; canonical tombstones use a normalized claim hash.
    public let contentHash: String

    public init(kind: MemoryEmbeddingCorpusKind, id: String, content: String) {
        self.kind = kind
        self.id = id
        self.content = content
        self.contentHash = SHA256Hex.of(utf8: content)
    }
}

public struct MemoryEmbeddingStagedRow: Sendable {
    public let row: MemoryEmbeddingCorpusRow
    public let result: MemoryEmbeddingItem

    public init(row: MemoryEmbeddingCorpusRow, result: MemoryEmbeddingItem) {
        self.row = row
        self.result = result
    }
}

public struct MemoryEmbeddingActivationFailure: Sendable, Equatable {
    public let epoch: String
    public let reason: String
    public let recordedAt: String
}

public struct MemoryEmbeddingEpochState: Sendable, Equatable {
    public let activeEpoch: String?
    public let dimensions: Int?
    public let activationFailure: MemoryEmbeddingActivationFailure?

    public var protected: Bool { activeEpoch != nil }
}

public struct MemoryEmbeddingEpochActivationReport: Sendable, Equatable {
    public let epoch: String
    public let memories: Int
    public let proposals: Int
    public let tombstones: Int
    public let unembeddable: Int

    public var total: Int { memories + proposals + tombstones }
}
