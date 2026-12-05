// Blueprint: | `DeskNoteArgs.swift` | Declared arguments for `DeskNoteArgs` |

struct DeskNoteArgs: DoorArgs {
    static let textField = DoorFieldDescriptor.string("text", "The note text.", required: true)
    static let doorFields = [DeskUpdateItemArgs.handleField, textField]

    let handle: String
    let text: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        handle = try door.string(DeskUpdateItemArgs.handleField)!
        text = try door.string(Self.textField)!
    }
}
