// Blueprint: | `EmbeddingProvider.swift` | Corpus and query embedding port: one usable vector for every text, or the model's own failure, and the passages a memory or a question longer than the model sees is read in |

public struct MemoryPassageSplit: Sendable {
    public let epoch: MemoryEmbeddingEpoch
    public let ranges: [Range<String.Index>]
    static let rule = 1
}

public protocol EmbeddingProvider: Sendable {
    var dimensions: Int { get }
    var modelId: String { get }
    var embeddingEpoch: MemoryEmbeddingEpoch { get throws }
    func embed(_ texts: [String]) async throws -> [[Float]]
    func embedWithEpoch(_ texts: [String]) async throws -> MemoryEmbeddingBatch
    func embedQueriesWithEpoch(_ texts: [String]) async throws -> MemoryEmbeddingBatch
    func passages(of text: String) -> MemoryPassageSplit?
    func queryPassages(of text: String) -> [String]
}

public extension EmbeddingProvider {
    func passages(of text: String) -> MemoryPassageSplit? { nil }
    func queryPassages(of text: String) -> [String] { [text] }

    func embedQueriesWithEpoch(_ texts: [String]) async throws -> MemoryEmbeddingBatch {
        try await embedWithEpoch(texts)
    }

    func embedWithEpoch(_ texts: [String]) async throws -> MemoryEmbeddingBatch {
        MemoryEmbeddingBatch(epoch: try embeddingEpoch, vectors: try await embed(texts))
    }
}
