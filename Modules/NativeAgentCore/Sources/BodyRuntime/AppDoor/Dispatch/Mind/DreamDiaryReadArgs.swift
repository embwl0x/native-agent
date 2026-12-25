import PersistenceCore
import DeskCore
import NativeAgentShared
import SenseCore
// Blueprint: | `DreamDiaryReadArgs.swift` | Declared arguments for `DreamDiaryReadArgs` |

struct DreamDiaryReadArgs: DoorArgs {
    static let dateField = DoorFieldDescriptor.string("date", "One night, including rested dreams. Local date word or YYYY-MM-DD.", format: "date")
    static let queryField = DoorFieldDescriptor.string("query", "Case-insensitive text search, newest matches first.")
    static let weeksField = DoorFieldDescriptor("weeks", ToolSchema.intSchema("Index only: how many weeks back to list. Default 8, max 52."), required: false)
    static let limitField = DoorFieldDescriptor("limit", ToolSchema.intSchema("Entries to return. For a search, default 10, max 25."), required: false)
    static let doorFields = [dateField, queryField, weeksField, limitField]

    let date: String?
    let query: String?
    let weeks: Int?
    let limit: Int?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        date = try door.string(Self.dateField)
        query = try door.string(Self.queryField)
        weeks = try door.int(Self.weeksField)
        limit = try door.int(Self.limitField)
    }
}
