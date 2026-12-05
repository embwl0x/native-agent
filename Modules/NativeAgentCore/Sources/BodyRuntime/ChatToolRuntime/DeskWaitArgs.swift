import PersistenceCore
// Blueprint: | `DeskWaitArgs.swift` | Declared arguments for `DeskWaitArgs` |

struct DeskWaitArgs: DoorArgs {
    static let handleField = DoorFieldDescriptor.string("handle", "The item's handle or visible Desk number.", required: true, subject: true)
    static let onField = DoorFieldDescriptor("on", ToolSchema.obj([
            ("anyOf", .array([
                ToolSchema.strSchema("A name, a sentence saying what you wait for, or a conversation id (a status only), or one observed Desk/experience id (released when it settles)."),
                ToolSchema.obj([("type", .string("array")), ("items", ToolSchema.strSchema("An observed Desk/experience id.")), ("minItems",
                    .int(1))]),
            ])),
        ]), required: true)
    static let noteField = DoorFieldDescriptor.string("note", "Optional explanation saved with the wait.")
    static let doorFields = [handleField, onField, noteField]

    let handle: String
    let on: DoorStringOrList
    let note: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        handle = try door.string(Self.handleField)!
        on = try door.stringOrList(Self.onField)!
        note = try door.string(Self.noteField)
    }
}
