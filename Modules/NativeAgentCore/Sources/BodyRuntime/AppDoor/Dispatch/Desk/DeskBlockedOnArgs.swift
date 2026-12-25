// Blueprint: | `DeskBlockedOnArgs.swift` | Declared arguments for `DeskBlockedOnArgs` |

struct DeskBlockedOnArgs: DoorArgs {
    static let handleField = DoorFieldDescriptor.thing("handle", DeskEntry.self, "The item's desk number (e.g. 2 or 2.1) or its stable handle.", required: true, subject: true)
    static let blockedOnField = DoorFieldDescriptor.string("blocked_on", "Comma-separated desk numbers/handles of the blockers. Empty string clears all blockers.", required: true)
    static let doorFields = [handleField, blockedOnField]

    let handle: String
    let blockedOn: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        handle = try door.thingID(Self.handleField)!
        blockedOn = try door.string(Self.blockedOnField)!
    }
}
