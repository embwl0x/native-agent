import PersistenceCore
// Blueprint: | `MemoryPatch+DoorUpdate.swift` | Decodes memory door update fields into a canonical patch |

extension MemoryPatch {
    init(update: JSONValue, embedding: [Float]?, epoch: MemoryEmbeddingEpoch?) {
        self.init(embedding: embedding, embeddingEpoch: epoch?.rawValue)
        guard case .object(let object) = update else { return }
        content = SwiftNativeMemoryV2.patchText(update)
        status = object["status"]?.stringValue
        lifecycle = object["lifecycle"]?.stringValue
        confidence = object["confidence"]?.numberValue(coercingStrings: false, finiteOnly: false)
        validFrom = object["valid_from"]?.stringValue
        validTo = object["valid_to"]?.stringValue
        observedAt = object["observed_at"]?.stringValue
        evidence = object["evidence"]
        let passthrough = object.filter { MemoryPatchContract.untypedPassthroughKeys.contains($0.key) }
        if !passthrough.isEmpty { metadataMerge = passthrough }
    }
}
