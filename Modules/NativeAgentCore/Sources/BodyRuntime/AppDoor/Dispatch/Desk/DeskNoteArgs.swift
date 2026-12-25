// Blueprint: | `DeskNoteArgs.swift` | A note on one Desk item |

struct DeskNoteArgs: DoorArgs {
    static let textField = DoorFieldDescriptor.string("text", "The note text.", required: true)
    static let doorFields = [DeskUpdateItemArgs.handleField, textField]

    let handle: String
    let text: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        handle = try door.thingID(DeskUpdateItemArgs.handleField)!
        text = try door.string(Self.textField)!
    }
}
