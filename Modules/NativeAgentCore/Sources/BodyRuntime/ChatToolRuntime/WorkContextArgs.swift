import PersistenceCore
// Blueprint: | `WorkContextArgs.swift` | Declared arguments for `WorkContextArgs` |

struct WorkContextArgs: DoorArgs {
    static let queryField = DoorFieldDescriptor.string("query", "The work or topic to pick back up, in ordinary words (1–400 characters).", required: true)
    static let sessionIDField = DoorFieldDescriptor.string("session_id", """
        Optional exact conversation to restrict historical evidence; null searches across conversations. Desk remains the current \
        shared Desk.
        """).nullable()
    static let limitField = DoorFieldDescriptor.int("limit", """
        Maximum Desk items and chat excerpts per source, default 3, range 1–4; null uses the default. Mail returns at most five \
        matches.
        """).nullable()
    static let deskOffsetField = DoorFieldDescriptor.int("desk_offset", "Omit initially; retained continuation for more current work.").nullable()
    static let historyOffsetField = DoorFieldDescriptor.int("history_offset", """
        Omit initially; retained continuation for more history with the same topic and selection policy.
        """).nullable()
    static let doorFields: [DoorFieldDescriptor] = [queryField, sessionIDField, limitField, deskOffsetField, historyOffsetField]
    let query: String
    let sessionID: String?
    let limit: Int?
    let deskOffset: Int?
    let historyOffset: Int?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        query = try door.requiredString(Self.queryField)
        sessionID = try door.string(Self.sessionIDField)
        limit = try door.numberLiteral(Self.limitField)?.wire.exactIntegerValue
        deskOffset = try door.numberLiteral(Self.deskOffsetField)?.wire.exactIntegerValue
        historyOffset = try door.numberLiteral(Self.historyOffsetField)?.wire.exactIntegerValue
    }
}
