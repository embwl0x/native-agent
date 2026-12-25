import PersistenceCore
// Blueprint: | `TraceUsageArgs.swift` | What a sum of recorded model calls takes |

struct TraceUsageArgs: DoorArgs {
    static let groupings = ["model", "provider", "purpose", "surface", "day", "turn"]
    static let byField = DoorFieldDescriptor.choice("by", groupings, """
        Group by model unless specified. Local days. limit selects newest groups. turn_id selects one turn.
        """)
    static let limitField = DoorFieldDescriptor.int("limit", "Groups to give, newest first.")
    static let filterFields = [TraceFilters.sinceField, TraceFilters.beforeField, TraceFilters.turnIDField, TraceFilters.sessionIDField, limitField]
    static let doorFields = [byField] + filterFields
    static let argumentNames = ["before": ["until"]]
    let by: String
    let filters: TraceFilters

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        by = try door.string(Self.byField) ?? "model"
        filters = try TraceFilters(door: &door, Self.filterFields)
    }
}
