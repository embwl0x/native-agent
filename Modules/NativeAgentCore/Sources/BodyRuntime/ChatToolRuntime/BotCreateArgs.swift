import Foundation
import PersistenceCore
// Blueprint: | `BotCreateArgs.swift` | Declared arguments for `BotCreateArgs` |

struct BotCreateArgs: StandingBotArgs {
    static let pausedField = DoorFieldDescriptor("paused", ToolSchema.nullable(ToolSchema.boolSchema("""
                Start with scheduled turns paused. Default false. Manual messages and run once remain available.
                """)), required: false)
    static let detailsField = BotListArgs.detailsField
    static func fields(minimumInterval: TimeInterval?) -> [DoorFieldDescriptor] {
        BotSettingsFields.fields(name: BotSettingsFields.nameField, brief: BotSettingsFields.briefField, minimumInterval: minimumInterval).all + [pausedField, detailsField]
    }
    static let doorFields = fields(minimumInterval: nil)

    let settings: BotSettingsFields
    let paused: Bool?
    let details: Bool?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        _ = door.omit { key, value in key != "schedule" && value == .string("") && Self.doorFields.contains { $0.name == key } }
        settings = try BotSettingsFields(door: &door)
        paused = try door.bool(Self.pausedField)
        details = try door.bool(Self.detailsField)
    }
}
