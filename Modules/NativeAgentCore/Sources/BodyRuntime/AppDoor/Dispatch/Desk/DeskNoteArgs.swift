// Blueprint: | `DeskNoteArgs.swift` | A note and its optional acknowledgment of a page reviewed this turn |

struct DeskNoteArgs: DoorArgs {
    static let textField = DoorFieldDescriptor.string("text", "The note text.", required: true)
    static let reviewedField = DoorFieldDescriptor.string("reviewed", "After examining a record.read work page, its review_id from this turn. Saves only through that page with the note.")
    static let doorFields = [DeskUpdateItemArgs.handleField, textField, reviewedField]

    let handle: String
    let text: String
    let reviewed: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        handle = try door.string(DeskUpdateItemArgs.handleField)!
        text = try door.string(Self.textField)!
        reviewed = try door.string(Self.reviewedField)
    }
}
