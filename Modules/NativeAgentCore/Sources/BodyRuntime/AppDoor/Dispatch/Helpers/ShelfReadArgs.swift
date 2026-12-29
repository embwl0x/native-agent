import NativeAgentCore
import PersistenceCore
// Blueprint: | `ShelfReadArgs.swift` | Declared arguments for `ShelfReadArgs` |

struct ShelfReadArgs: StandingBotArgs {
    static let idField = DoorFieldDescriptor("id", ThingArgument.nullable(ThingArgument.schema(BotEntry.self, """
        One helper, or its exact name. A unique saved agent contact's name or address reads that contact's \
        conversation as agent.read does, with limit only.
        """)), required: false)
    static let sinceField = DoorFieldDescriptor.string("since",
        "Exclusive start: a local day, a length like 3h or an ISO 8601 time with time zone.", format: "date-time").nullable()
    static let topicField = DoorFieldDescriptor("topic", ToolSchema.nullable(ToolSchema.strSchema("Text to find in replies.")), required: false)
    static let limitField = DoorFieldDescriptor("limit", ToolSchema.nullable(ToolSchema.intSchema("Replies, default 20, at most 100.", minimum: 1)), required: false)
    static let includeReadField = DoorFieldDescriptor("include_read", ToolSchema.nullable(ToolSchema.boolSchema()), required: false)
    static let markReadField = DoorFieldDescriptor("mark_read", ToolSchema.nullable(ToolSchema.boolSchema("Mark only returned entries read. Default false.")), required: false)
    static let sortField = DoorFieldDescriptor.suggestedString("sort", ["newest_first", "oldest_first", "oldest_unread"],
        "Default newest_first; oldest_unread selects unread only. newest, latest, recent, desc, oldest, earliest and asc read the same.").nullable()
    static let offsetField = DoorFieldDescriptor("offset", ToolSchema.nullable(ToolSchema.intSchema("Zero-based offset in matching replies. Use without cursor.", minimum: 0)), required: false)
    static let cursorField = DoorFieldDescriptor("cursor", ToolSchema.nullable(ToolSchema.strSchema("next_cursor from the previous page.")), required: false)
    static let doorFields = [
        idField, sinceField, topicField, limitField, includeReadField, markReadField,
        sortField, offsetField, cursorField
    ]

    let id: String?
    let since: String?
    let topic: String?
    let limit: Int?
    let includeRead: Bool?
    let markRead: Bool?
    let sort: String?
    let offset: Int?
    let cursor: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        _ = door.omit { _, value in value == .string("") }
        id = try door.thingID(Self.idField)
        since = try door.string(Self.sinceField)
        topic = try door.string(Self.topicField)
        limit = try door.int(Self.limitField)
        includeRead = try door.bool(Self.includeReadField)
        markRead = try door.bool(Self.markReadField)
        sort = try door.string(Self.sortField)
        offset = try door.int(Self.offsetField)
        cursor = try door.string(Self.cursorField)
    }
}
