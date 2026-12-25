import PersistenceCore
// Blueprint: | `TraceCallsArgs.swift` | What a read of one action's kept calls takes |

struct TraceCallsArgs: DoorArgs {
    static let actionField = DoorFieldDescriptor.string("action", "One action by its exact name.", required: true)
    static let limitField = DoorFieldDescriptor.int("limit", "Calls to give: 1 unless asked, at most 20 for a model.")
    static let filterFields = [limitField, TraceFilters.sinceField, TraceFilters.beforeField, TraceFilters.scopeField,
                               TraceFilters.sessionIDField, TraceFilters.turnIDField, TraceFilters.receiptIDField]
    static let doorFields = [actionField] + filterFields
    static let argumentNames = ["before": ["until"], "action": ["name"]]
    let action: String
    let filters: TraceFilters

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        action = try door.requiredString(Self.actionField)
        filters = try TraceFilters(door: &door, Self.filterFields)
    }
}
