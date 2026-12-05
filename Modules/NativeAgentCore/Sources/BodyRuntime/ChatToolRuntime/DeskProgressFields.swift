import PersistenceCore
// Blueprint: | `DeskProgressFields.swift` | Declared arguments for `DeskProgressFields` |

struct DeskProgressFields: DoorObjectSchema {
    static let doneField = DoorFieldDescriptor("done", ToolSchema.intSchema("Completed units."), required: true)
    static let totalField = DoorFieldDescriptor("total", ToolSchema.intSchema("Total units; must be greater than zero."), required: true)
    static let noteField = DoorFieldDescriptor.string("note", "Optional concise progress note.")
    static let doorFields = NonEmptyFields(doneField, totalField, noteField)

    let done: Int
    let total: Int
    let note: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        done = try door.int(Self.doneField)!
        total = try door.int(Self.totalField)!
        note = try door.string(Self.noteField)
    }
}
