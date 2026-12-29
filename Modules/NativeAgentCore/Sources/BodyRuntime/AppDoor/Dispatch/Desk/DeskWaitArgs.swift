import Foundation
import PersistenceCore
import DeskCore
// Blueprint: | `DeskWaitArgs.swift` | Declared arguments for `DeskWaitArgs` |

struct DeskWaitArgs: DoorArgs {
    static let handleField = DoorFieldDescriptor.thing("handle", DeskEntry.self, "The item's handle or visible Desk number.", required: true, subject: true)
    static let onField = DoorFieldDescriptor("on", AppActions.causeSchema, required: true)
    static let noteField = DoorFieldDescriptor.string("note", "Optional explanation saved with the wait.")
    static let doorFields = [handleField, onField, noteField]

    let handle: String
    let on: JSONValue
    let note: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        handle = try door.thingID(Self.handleField)!
        on = try door.value(Self.onField)!
        note = try door.string(Self.noteField)
    }
}
