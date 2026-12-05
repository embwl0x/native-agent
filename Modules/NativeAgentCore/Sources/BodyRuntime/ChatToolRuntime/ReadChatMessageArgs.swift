import PersistenceCore
// Blueprint: | `ReadChatMessageArgs.swift` | Declared arguments for `ReadChatMessageArgs` |

struct ReadChatMessageArgs: DoorArgs {
    static let messageIDField = DoorFieldDescriptor.string("message_id", "The message_id from a work.context or chat.search source locator.", required: true)
    static let sessionIDField = DoorFieldDescriptor.string("session_id", """
        Optional conversation id the message belongs to. Omit to look through every transcript, newest first.
        """)
    static let offsetField = DoorFieldDescriptor.int("offset", """
        Character offset into the message, default 0. Pass the previous response's next_offset for the following page.
        """, minimum: 0)
    static let limitField = DoorFieldDescriptor.int("limit", "Characters per page, default 8000, capped at 16000.", minimum: 1, maximum: 16_000)
    static let doorFields: [DoorFieldDescriptor] = [messageIDField, sessionIDField, offsetField, limitField]
    let messageID: String
    let sessionID: String?
    let offset: Int?
    let limit: Int?

    init(historyID: String, offset: Int, limit: Int) {
        messageID = historyID
        self.offset = offset
        self.limit = limit
        sessionID = nil
    }

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        messageID = try door.requiredString(Self.messageIDField)
        sessionID = try door.string(Self.sessionIDField)
        offset = try door.numberLiteral(Self.offsetField)?.wire.exactIntegerValue
        limit = try door.int(Self.limitField)
    }
}
