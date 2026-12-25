import DeskCore
// Blueprint: | `DeskSetCadenceArgs.swift` | Declared arguments for `DeskSetCadenceArgs` |

struct DeskSetCadenceArgs: DoorArgs {
    static let modeField = DoorFieldDescriptor.choice("mode", CadenceMode.names, "\(CadenceMode.names.joined(separator: " | ")).", required: true)
    static let intervalField = DoorFieldDescriptor.string("interval", "Optional refresh interval (e.g. \"1h\", \"1d\").")
    static let staleAfterField = DoorFieldDescriptor.string("stale_after", "Optional staleness window after which the item is considered stale.")
    static let refreshSourcesField = DoorFieldDescriptor.string("refresh_sources", "Optional comma-separated list of refresh sources.")
    static let doorFields = [DeskUpdateItemArgs.handleField, modeField, intervalField, staleAfterField, refreshSourcesField]

    let handle: String
    let mode: String
    let interval: String?
    let staleAfter: String?
    let refreshSources: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        handle = try door.thingID(DeskUpdateItemArgs.handleField)!
        mode = try door.string(Self.modeField)!
        interval = try door.string(Self.intervalField)
        staleAfter = try door.string(Self.staleAfterField)
        refreshSources = try door.string(Self.refreshSourcesField)
    }
}
