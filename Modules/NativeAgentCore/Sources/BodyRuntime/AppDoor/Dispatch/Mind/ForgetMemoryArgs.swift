// Blueprint: | `ForgetMemoryArgs.swift` | Declared arguments for `ForgetMemoryArgs` |

struct ForgetMemoryArgs: DoorArgs {
    static let idField = DoorFieldDescriptor.string("id", "The id from memory.list, memory.recall, or a Memories item without its memory: prefix.", required: true)
    static let doorFields: [DoorFieldDescriptor] = [idField]
    let id: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        id = try door.requiredString(Self.idField)
    }
}
