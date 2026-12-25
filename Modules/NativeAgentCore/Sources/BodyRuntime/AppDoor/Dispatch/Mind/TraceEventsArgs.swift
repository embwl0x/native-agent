import PersistenceCore
// Blueprint: | `TraceEventsArgs.swift` | What a read of recorded events takes |

struct TraceEventsArgs: DoorArgs {
    static let doorFields = [
        TraceFilters.kindField, TraceFilters.nameField, TraceFilters.statusField, TraceFilters.sinceField, TraceFilters.beforeField,
        TraceFilters.limitField, TraceFilters.offsetField, TraceFilters.completedTurnsField, TraceFilters.turnIDField, TraceFilters.scopeField,
        TraceFilters.sessionIDField, TraceFilters.eventReceiptField, TraceFilters.fieldsField,
    ]
    static let argumentNames = ["before": ["until"], "name": ["action"]]
    let filters: TraceFilters

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        filters = try TraceFilters(door: &door, Self.doorFields)
    }
}
