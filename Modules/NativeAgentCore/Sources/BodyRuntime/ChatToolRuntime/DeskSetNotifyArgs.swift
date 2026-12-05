import PersistenceCore
// Blueprint: | `DeskSetNotifyArgs.swift` | Declared arguments for `DeskSetNotifyArgs` |

struct DeskSetNotifyArgs: DoorArgs {
    static let levelField = DoorFieldDescriptor("level", ToolSchema.enumStringSchema(["quiet", "digest", "direct", "urgent"], "quiet | digest | direct | urgent."), required: true)
    static let onField = DoorFieldDescriptor.string("on", """
        Optional comma-separated triggers: state_change | blocked | done | explicit. Use explicit alone for a one-time \
        announcement.
        """)
    static let cooldownField = DoorFieldDescriptor.string("cooldown", "Optional notify cooldown (e.g. \"6h\").")
    static let doorFields = [DeskUpdateItemArgs.handleField, levelField, onField, cooldownField]

    let handle: String
    let level: String
    let on: String?
    let cooldown: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        handle = try door.string(DeskUpdateItemArgs.handleField)!
        level = try door.string(Self.levelField)!
        on = try door.string(Self.onField)
        cooldown = try door.string(Self.cooldownField)
    }
}
