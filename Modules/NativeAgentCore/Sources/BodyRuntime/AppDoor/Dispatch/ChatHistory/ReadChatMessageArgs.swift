import PersistenceCore
// Blueprint: | `ReadChatMessageArgs.swift` | Declared arguments for `ReadChatMessageArgs`, or the place a `history:` pointer names |

struct ReadChatMessageArgs: DoorArgs {
    static let messageIDField = DoorFieldDescriptor.thing("message_id", SavedMessage.self, "Message id, heard turn id or history pointer.", required: true)
    static let sessionIDField = DoorFieldDescriptor.thing("session_id", ConversationEntry.self, """
        Optional conversation id the message belongs to. Omit to look through every transcript, newest first.
        """)
    static let offsetField = DoorFieldDescriptor.int("offset", """
        Character offset into the message, default 0. Pass the previous response's next_offset for the following page.
        """, minimum: 0)
    static let limitField = DoorFieldDescriptor.int("limit", "Characters per page, default 8000, capped at 16000.", minimum: 1)
    static let doorFields: [DoorFieldDescriptor] = [messageIDField, sessionIDField, offsetField, limitField]
    let messageID: String
    let sessionID: String?
    let offset: Int?
    let limit: Int?
    let place: HistoryPlace?

    init(place: HistoryPlace, offset: Int, limit: Int) {
        messageID = place.message
        self.offset = offset
        self.limit = limit
        sessionID = place.session
        self.place = place
    }

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        let raw = try door.requiredThing(Self.messageIDField).id
        guard let ref = try HistoryPlace(reference: raw, session: door.thingID(Self.sessionIDField)) else {
            throw DoorDecodeError(path: door.path + ".message_id", accepted: "one message in one conversation")
        }
        messageID = ref.message
        sessionID = ref.session
        offset = try door.int(Self.offsetField)
        limit = try door.int(Self.limitField)
        place = nil
    }
}
