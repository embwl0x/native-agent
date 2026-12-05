import Darwin
import MindCore
import PersistenceCore
// Blueprint: | `ShellArgs.swift` | Declared arguments for `ShellArgs` |

struct ShellArgs: ShellCommandArgs {
    static let cmdField = DoorFieldDescriptor.string("cmd", "Required. The shell command line. Passed as -c argument to /bin/sh.", required: true)
    static let cwdField = DoorFieldDescriptor.string("cwd", """
        Existing directory; defaults to the workspace and resolves relative paths there. Use explicit cwd for the source \
        checkout. Active Full Mac may select an ordinary absolute external project; sensitive authority and protected \
        system paths remain denied.
        """)
    static let timeoutSecondsField = DoorFieldDescriptor.int("timeout_seconds", "Optional. Default 120, max 600. Subprocess group gets SIGTERM then SIGKILL after 2s.")
    static let doorFields = [cmdField, cwdField, timeoutSecondsField]
    let cmd: String
    let cwd: String?
    let timeoutSeconds: Int?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        cmd = try door.requiredString(Self.cmdField)
        cwd = try door.string(Self.cwdField)
        timeoutSeconds = try door.numberLiteral(Self.timeoutSecondsField)?.wire.exactIntegerValue
    }
}
