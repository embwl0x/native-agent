import HashTreeCollections
import NativeAgentCore
// Blueprint: | `ContextVectorIndex.swift` | Generation-held vector index and similarity lookup |

struct ContextVectorIndex: Sendable, Equatable {
    struct Location: Equatable, Sendable {
        let model: String
        let width: Int
    }

    private(set) var models: TreeDictionary<String, TreeDictionary<Int, VectorMatrix<ContextAtomID>>>
    private var locations: TreeDictionary<ContextAtomID, Location>

    init(_ atoms: [ContextStoredAtom]) {
        var groups: [String: [(ContextAtomID, VectorReading)]] = [:]
        locations = [:]
        for atom in atoms.sorted(by: { $0.draft.id < $1.draft.id }) {
            guard let embedding = atom.draft.embedding, let vector = VectorReading(embedding.values) else { continue }
            let model = embedding.modelFingerprint
            groups[model, default: []].append((atom.draft.id, vector))
            locations[atom.draft.id] = Location(model: model, width: vector.width)
        }
        models = TreeDictionary(groups.mapValues { TreeDictionary(VectorMatrix.grouped($0, centering: true)) })
    }

    mutating func remove(_ id: ContextAtomID) {
        guard let location = locations.removeValue(forKey: id) else { return }
        models[location.model]?[location.width]?.remove(id)
        if models[location.model]?[location.width]?.count == 0 { models[location.model]?[location.width] = nil }
        if models[location.model]?.isEmpty == true { models[location.model] = nil }
    }

    mutating func set(_ atom: ContextStoredAtom) {
        let id = atom.draft.id
        guard let embedding = atom.draft.embedding, let vector = VectorReading(embedding.values) else {
            remove(id)
            return
        }
        let location = Location(model: embedding.modelFingerprint, width: vector.width)
        if locations[id] != location {
            remove(id)
            locations[id] = location
        }
        models[location.model, default: [:]][location.width,
            default: VectorMatrix([], width: location.width, centering: true)].set(vector, for: id)
    }

}
