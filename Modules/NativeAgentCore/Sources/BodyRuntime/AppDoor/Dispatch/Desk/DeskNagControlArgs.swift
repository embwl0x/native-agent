import PersistenceCore
// Blueprint: | `DeskNagControlArgs.swift` | Declared arguments for `DeskNagControlArgs` |

struct DeskNagControlArgs: DoorArgs {
    static let actionField = DoorFieldDescriptor("action", ToolSchema.enumStringSchema(["enable", "disable", "mute", "unmute", "proposal", "status", "read"], """
        enable | disable | mute | unmute | proposal | status. proposal evaluates the notify loop without committing or \
        delivering. read is an alias for status.
        """), required: true)
    static let scopeKindField = DoorFieldDescriptor("scope_kind", ToolSchema.enumStringSchema(["global", "project", "item"],
        "global (default) | project | item. Which switch enable/disable flips."), required: false)
    static let scopeIDField = DoorFieldDescriptor.string("scope_id", """
        Required for scope_kind=project (the project name) or item (the desk number, e.g. 2.1, or its stable handle).
        """)
    static let untilField = DoorFieldDescriptor.string("until",
        "Mute until a local date word, yyyy-MM-dd day or full ISO timestamp. Omit to mute indefinitely.", format: "date")
    static let doorFields = [actionField, scopeKindField, scopeIDField, untilField]

    let action: String
    let scopeKind: String?
    let scopeID: String?
    let until: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        action = try door.string(Self.actionField)!
        scopeKind = try door.string(Self.scopeKindField)
        scopeID = try door.string(Self.scopeIDField)
        until = try door.string(Self.untilField)
    }
}
