import PersistenceCore
// Blueprint: | `RemoteNodeExecuteArgs.swift` | Declared remote-node execution arguments |

struct RemoteNodeExecuteArgs: DoorArgs {
    static let nodeIDField = DoorFieldDescriptor.string("node_id", "Required node id from node.list.", required: true)
    static let executableField = DoorFieldDescriptor.string("executable", "Required absolute executable path; must exactly match the node allowlist.", required: true)
    static let argumentsField = DoorFieldDescriptor.strings("arguments", """
        Optional argv values. Values are individually shell-quoted; multiline/NUL arguments are rejected.
        """)
    static let timeoutSecondsField = DoorFieldDescriptor.int("timeout_seconds", "Optional. Default 60, clamped 1...300.")
    static let doorFields = [nodeIDField, executableField, argumentsField, timeoutSecondsField]
    let nodeID: String
    let executable: String
    let arguments: [String]?
    let timeoutSeconds: Int?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        nodeID = try door.requiredString(Self.nodeIDField)
        executable = try door.requiredString(Self.executableField)
        arguments = try door.strings(Self.argumentsField)
        timeoutSeconds = try door.numberLiteral(Self.timeoutSecondsField)?.wire.exactIntegerValue
    }
}
