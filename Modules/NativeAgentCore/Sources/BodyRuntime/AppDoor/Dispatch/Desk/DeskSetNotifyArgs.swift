import DeskCore
// Blueprint: | `DeskSetNotifyArgs.swift` | Declared arguments for `DeskSetNotifyArgs` |

struct DeskSetNotifyArgs: DoorArgs {
    static let levelField = DoorFieldDescriptor.choice("level", NotifyLevel.names, "\(NotifyLevel.names.joined(separator: " | ")).", required: true)
    static let onField = DoorFieldDescriptor.string("on", """
        Optional comma-separated triggers: \(NotifyPolicy.triggerNames.joined(separator: " | ")). \
        Use \(NotifyPolicy.explicitTrigger) alone for a one-time announcement.
        """)
    static let cooldownField = DoorFieldDescriptor.string("cooldown", "Optional notify cooldown (e.g. \"6h\").")
    static let doorFields = [DeskUpdateItemArgs.handleField, levelField, onField, cooldownField]

    let handle: String
    let level: String
    let on: String?
    let cooldown: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        handle = try door.thingID(DeskUpdateItemArgs.handleField)!
        level = try door.string(Self.levelField)!
        on = try door.string(Self.onField)
        cooldown = try door.string(Self.cooldownField)
    }
}
