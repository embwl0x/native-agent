import PersistenceCore
// Blueprint: | `BotListArgs.swift` | Declared arguments for `BotListArgs` |

struct BotListArgs: StandingBotArgs {
    static let detailsField = DoorFieldDescriptor("details", ToolSchema.nullable(ToolSchema.boolSchema()), required: false)
    static let idField = DoorFieldDescriptor(BotDeleteArgs.idField.name, ThingArgument.nullable(BotDeleteArgs.idField.schema), required: false)
    static let includeModelsField = DoorFieldDescriptor("include_models", ToolSchema.nullable(ToolSchema.boolSchema()), required: false)
    static let doorFields = [detailsField, idField, includeModelsField]

    let details: Bool?
    let id: String?
    let includeModels: Bool?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        details = try door.bool(Self.detailsField)
        id = try door.thingID(Self.idField)
        includeModels = try door.bool(Self.includeModelsField)
    }
}
