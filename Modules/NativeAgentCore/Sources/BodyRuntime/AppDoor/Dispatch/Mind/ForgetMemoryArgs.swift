// Blueprint: | `ForgetMemoryArgs.swift` | Declared arguments for `ForgetMemoryArgs` |

struct ForgetMemoryArgs: DoorArgs {
    static let idField = DoorFieldDescriptor.thing("id", MemoryEntry.self, "The id from memory.list, memory.recall, or a Memories item without its memory: prefix.", required: true)
    static let doorFields: [DoorFieldDescriptor] = [idField]
    let id: ThingGiven

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        id = try door.requiredThing(Self.idField)
    }
}
