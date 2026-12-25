import HashTreeCollections
import NativeAgentCore
// Blueprint: | `ContextVectorIndex.swift` | The mind table's vectors, one matrix to a model and width, each vector under its memory's row number |

struct ContextVectorIndex: Sendable {
    private struct Location: Equatable, Sendable {
        let model: String
        let width: Int
    }

    private(set) var models: TreeDictionary<String, TreeDictionary<Int, VectorMatrix<Int>>>
    private var locations: TreeDictionary<Int, Location>

    init(_ rows: [(row: Int, embedding: ContextEmbedding?)]) {
        var groups: [String: [(Int, VectorReading)]] = [:]
        locations = [:]
        for (row, embedding) in rows {
            guard let embedding, let vector = VectorReading(embedding.values) else { continue }
            groups[embedding.modelFingerprint, default: []].append((row, vector))
            locations[row] = Location(model: embedding.modelFingerprint, width: vector.width)
        }
        models = TreeDictionary(groups.mapValues { TreeDictionary(VectorMatrix.grouped($0, centering: true)) })
    }

    mutating func remove(_ row: Int) {
        guard let location = locations.removeValue(forKey: row) else { return }
        models[location.model]?[location.width]?.remove(row)
        if models[location.model]?[location.width]?.count == 0 { models[location.model]?[location.width] = nil }
        if models[location.model]?.isEmpty == true { models[location.model] = nil }
    }

    mutating func set(_ embedding: ContextEmbedding?, for row: Int) {
        guard let embedding, let vector = VectorReading(embedding.values) else {
            remove(row)
            return
        }
        let location = Location(model: embedding.modelFingerprint, width: vector.width)
        if locations[row] != location {
            remove(row)
            locations[row] = location
        }
        models[location.model, default: [:]][location.width,
            default: VectorMatrix([], width: location.width, centering: true)].set(vector, for: row)
    }
}
