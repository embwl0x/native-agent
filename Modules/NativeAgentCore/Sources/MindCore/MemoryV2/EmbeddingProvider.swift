// Blueprint: | `EmbeddingProvider.swift` | Corpus and query embedding port with per-item and epoch evidence |

public protocol EmbeddingProvider: Sendable {
    var dimensions: Int { get }
    var modelId: String { get }
    var embeddingEpoch: MemoryEmbeddingEpoch { get throws }
    func embed(_ texts: [String]) async throws -> [[Float]]
    func embedWithEpoch(_ texts: [String]) async throws -> MemoryEmbeddingBatch
    func embedItemsWithEpoch(_ texts: [String]) async throws -> MemoryEmbeddingItemBatch
    /// Search queries, in the same space as the stored text they are scored against. Never for text that is stored.
    func embedQueriesWithEpoch(_ texts: [String]) async throws -> MemoryEmbeddingBatch
}

public extension EmbeddingProvider {
    func embedItemsWithEpoch(_ texts: [String]) async throws -> MemoryEmbeddingItemBatch {
        let batch = try await embedWithEpoch(texts)
        return MemoryEmbeddingItemBatch(epoch: batch.epoch, items: batch.vectors.map { .vector($0) })
    }

    func embedQueriesWithEpoch(_ texts: [String]) async throws -> MemoryEmbeddingBatch {
        try await embedWithEpoch(texts)
    }

    func embedWithEpoch(_ texts: [String]) async throws -> MemoryEmbeddingBatch {
        MemoryEmbeddingBatch(epoch: try embeddingEpoch, vectors: try await embed(texts))
    }
}
