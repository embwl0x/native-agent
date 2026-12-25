// Blueprint: | `DeskDeferArgs.swift` | Declared arguments for `DeskDeferArgs` |

struct DeskDeferArgs: DoorArgs {
    static let untilField = DoorFieldDescriptor.string("until", "A local date word, yyyy-MM-dd day or full ISO timestamp. Empty string clears the deferral.",
        required: true, format: "date")
    static let doorFields = [DeskBlockedOnArgs.handleField, untilField]

    let handle: String
    let until: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        handle = try door.thingID(DeskBlockedOnArgs.handleField)!
        until = try door.string(Self.untilField)!
    }
}
