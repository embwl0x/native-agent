// Blueprint: | `ScratchpadReadArgs.swift` | Declared arguments for `ScratchpadReadArgs` |

struct ScratchpadReadArgs: DoorArgs {
    static let keyField = DoorFieldDescriptor.string("key", "Optional scratch key. If omitted, returns bounded scratch keys and values.")
    static let sessionIDField = DoorFieldDescriptor.string("session_id", "Optional conversation id; injected by the app for normal chat/Telegram turns.")
    static let doorFields = [keyField, sessionIDField]
    let key: String?
    let sessionID: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        key = try door.string(Self.keyField)
        sessionID = try door.string(Self.sessionIDField)
    }
}
