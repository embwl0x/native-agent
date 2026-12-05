// Blueprint: | `ContextLookupArgs.swift` | Declared arguments for `ContextLookupArgs` |

struct ContextLookupArgs: DoorArgs {
    static let queryField = DoorFieldDescriptor.string("query", "Capability or feature text to search for. Empty returns the first bounded feature-surface records.")
    static let typeField = DoorFieldDescriptor.string("type", "Optional operation: lookup_feature_surface.")
    static let doorFields = [queryField, typeField]
    let query: String?
    let type: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        query = try door.string(Self.queryField)
        type = try door.string(Self.typeField)
    }
}
