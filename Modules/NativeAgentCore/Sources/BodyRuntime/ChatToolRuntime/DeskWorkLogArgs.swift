// Blueprint: | `DeskWorkLogArgs.swift` | Declared arguments for `DeskWorkLogArgs` |

struct DeskWorkLogArgs: DoorArgs {
    static let handleField = DoorFieldDescriptor.string("handle", "The Desk item's stable handle or its view number. Example: \"1\" from desk.read.", required: true, subject: true)
    static let receiptField = DoorFieldDescriptor.string("receipt", "What I did / learned this work session.", required: true)
    static let doorFields = [handleField, receiptField]

    let handle: String
    let receipt: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        handle = try door.string(Self.handleField)!
        receipt = try door.string(Self.receiptField)!
    }
}
