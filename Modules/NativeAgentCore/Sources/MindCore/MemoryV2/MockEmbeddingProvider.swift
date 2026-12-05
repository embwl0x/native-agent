import NativeAgentShared
import Darwin
// Blueprint: | `MockEmbeddingProvider.swift` | Explicit deterministic mock embeddings and unit normalization |

public struct MockEmbeddingProvider: EmbeddingProvider {
    public let dimensions: Int
    public let modelId: String = "mock"

    public init(dimensions: Int = 384) {
        self.dimensions = dimensions
    }

    public var embeddingEpoch: MemoryEmbeddingEpoch {
        MemoryEmbeddingEpoch(
            backend: "deterministic-mock",
            modelID: modelId,
            modelArtifactDigest: "fnv1a64-xorshift64star-v1",
            tokenizerArtifactDigest: "none",
            preprocessing: "exact-utf8",
            pooling: "synthetic-vector-fill",
            normalization: "l2",
            dimensions: dimensions,
            maximumSequenceLength: nil
        )
    }

    @concurrent public func embed(_ texts: [String]) async throws -> [[Float]] {
        texts.map { Self.vector(for: $0, dim: dimensions) }
    }

    private static func vector(for text: String, dim: Int) -> [Float] {
        var state = StableHash.fnv1a64(text)
        if state == 0 { state = 0x9E3779B97F4A7C15 }
        var out = [Float](repeating: 0, count: dim)
        for i in 0..<dim {
            state ^= state >> 12
            state ^= state << 25
            state ^= state >> 27
            let mixed = state &* 0x2545F4914F6CDD1D
            let unit = (Double(mixed >> 11) / Double(1 << 53)) * 2.0 - 1.0
            out[i] = Float(unit)
        }
        // L2 normalize so cosine similarity == dot product.
        var sumsq: Float = 0
        for v in out { sumsq += v * v }
        let norm = sumsq > 0 ? sqrtf(sumsq) : 1
        for i in 0..<dim { out[i] /= norm }
        return out
    }
}
