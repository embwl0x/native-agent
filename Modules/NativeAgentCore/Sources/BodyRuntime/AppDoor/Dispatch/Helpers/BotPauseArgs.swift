import PersistenceCore
// Blueprint: | `BotPauseArgs.swift` | Declared arguments for `BotPauseArgs` |

struct BotPauseArgs: StandingBotArgs {
    static let idField = BotDeleteArgs.idField
    static let pausedField = DoorFieldDescriptor("paused", ToolSchema.boolSchema(), required: true)
    static let detailsField = BotListArgs.detailsField
    static let doorFields = [idField, pausedField, detailsField]

    let id: String
    let paused: Bool
    let details: Bool?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        id = try door.thingID(Self.idField) ?? ""
        paused = try door.bool(Self.pausedField)!
        details = try door.bool(Self.detailsField)
    }
}
