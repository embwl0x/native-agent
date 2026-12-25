import Foundation
// Blueprint: | `BotUpdateArgs.swift` | Declared arguments for `BotUpdateArgs` |

struct BotUpdateArgs: StandingBotArgs {
    static let idField = BotDeleteArgs.idField
    static let detailsField = BotListArgs.detailsField
    static func fields(minimumInterval: TimeInterval?) -> [DoorFieldDescriptor] {
        let settings = BotSettingsFields.edits(minimumInterval: minimumInterval)
        let schema = DoorArgsContract(fields: settings.all + [BotSettingsFields.notebookField],
            constraints: BotSettingsFields.constraints).schema
        return [idField, DoorFieldDescriptor("fields", schema, required: true), detailsField]
    }
    static let doorFields = fields(minimumInterval: nil)

    let id: String
    let settings: BotSettingsFields
    let details: Bool?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        id = try door.thingID(Self.idField) ?? ""
        settings = try door.object(door.declaredField("fields"), as: BotSettingsFields.self)!
        details = try door.bool(Self.detailsField)
    }
}
