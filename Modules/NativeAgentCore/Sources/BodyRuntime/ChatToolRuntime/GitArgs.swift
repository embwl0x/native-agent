import MindCore
import PersistenceCore
// Blueprint: | `GitArgs.swift` | Declared arguments for `GitArgs` |

struct GitArgs: DoorArgs {
    static let argsField = DoorFieldDescriptor.strings("args", "Required exact argv, including empty arguments, e.g. ['status','--short'].", minItems: 1, required: true)
    static let cwdField = DoorFieldDescriptor.string("cwd", """
        Optional existing working directory. Relative paths resolve in the canonical NativeAgent workspace/source checkout. \
        Active Full Mac may select an ordinary absolute external project; sensitive authority and protected system paths \
        remain denied.
        """)
    static let timeoutSecondsField = DoorFieldDescriptor.int("timeout_seconds", "Optional. Default 60, max 600.")
    static let doorFields = [argsField, cwdField, timeoutSecondsField]
    let args: [String]
    let cwd: String?
    let timeoutSeconds: Int?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        args = try door.strings(Self.argsField)!
        cwd = try door.string(Self.cwdField)
        timeoutSeconds = try door.numberLiteral(Self.timeoutSecondsField)?.wire.exactIntegerValue
    }
}
