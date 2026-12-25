import PersistenceCore
// Blueprint: | `TraceReceiptsArgs.swift` | What a read of dispatch receipts takes |

struct TraceReceiptsArgs: DoorArgs {
    static let doorFields = [
        TraceFilters.nameField, TraceFilters.effectsOnlyField, TraceFilters.statusField, TraceFilters.sinceField, TraceFilters.beforeField,
        TraceFilters.limitField, TraceFilters.offsetField, TraceFilters.completedTurnsField, TraceFilters.turnIDField, TraceFilters.scopeField,
        TraceFilters.sessionIDField, TraceFilters.receiptIDField, TraceFilters.fieldsField,
    ]
    static let argumentNames = ["before": ["until"], "name": ["action"]]
    let filters: TraceFilters

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        filters = try TraceFilters(door: &door, Self.doorFields)
    }
}
