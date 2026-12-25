// Blueprint: | `DeskUpdateItemArgs.swift` | Declared arguments for `DeskUpdateItemArgs` |

struct DeskUpdateItemArgs: DoorArgs {
    static let handleField = DoorFieldDescriptor.thing("handle", DeskEntry.self, "The item's desk number (4, 2.1, desk.4) or stable handle.", required: true, subject: true)
    static let titleField = DoorFieldDescriptor.string("title", "New title (optional).")
    static let summaryField = DoorFieldDescriptor.string("summary", "New one-line summary (optional).")
    static let doorFields = [handleField, titleField, summaryField]

    let handle: String
    let title: String?
    let summary: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        handle = try door.thingID(Self.handleField)!
        title = try door.string(Self.titleField)
        summary = try door.string(Self.summaryField)
    }
}
