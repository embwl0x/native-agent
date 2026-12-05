import PersistenceCore
// Blueprint: | `WebSearchArgs.swift` | Declared arguments for `WebSearchArgs` |

struct WebSearchArgs: DoorArgs {
    static let queryField = DoorFieldDescriptor.string("query", required: true)
    static let categoriesField = DoorFieldDescriptor.string("categories", "Optional SearXNG category, such as news, it or science.")
    static let timeRangeField = DoorFieldDescriptor("time_range", ToolSchema.enumStringSchema(["day", "week", "month", "year"],
        "Optional recency: pages from the past day, week, month or year."), required: false)
    static let doorFields = [queryField, categoriesField, timeRangeField]
    let query: String
    let categories: String?
    let timeRange: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        query = try door.requiredString(Self.queryField)
        categories = try door.string(Self.categoriesField)
        timeRange = try door.string(Self.timeRangeField)
    }
}
