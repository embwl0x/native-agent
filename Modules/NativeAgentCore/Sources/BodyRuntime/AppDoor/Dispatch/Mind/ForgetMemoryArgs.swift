// Blueprint: | `ForgetMemoryArgs.swift` | Declared arguments for `ForgetMemoryArgs` |

struct ForgetMemoryArgs: DoorArgs {
    static let idField = DoorFieldDescriptor.string("id", "The memory id from app memory.list or memory.recall.", required: true)
    static let doorFields: [DoorFieldDescriptor] = [idField]
    let id: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        id = try door.requiredString(Self.idField)
    }
}
