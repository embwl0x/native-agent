// Blueprint: | `AgentIntrospectArgs.swift` | Declared arguments for `AgentIntrospectArgs` |

struct AgentIntrospectArgs: DoorArgs {
    static let detailField = DoorFieldDescriptor.choice("detail", ["compact", "full"], "compact (default) or full diagnostics")
    static let sessionIDField = DoorFieldDescriptor.string("session_id", "Optional conversation scope; supplied automatically in a turn.")
    static let doorFields: [DoorFieldDescriptor] = [detailField, sessionIDField]
    let detail: String?
    let sessionID: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        detail = try door.string(Self.detailField)
        sessionID = try door.string(Self.sessionIDField)
    }
}
