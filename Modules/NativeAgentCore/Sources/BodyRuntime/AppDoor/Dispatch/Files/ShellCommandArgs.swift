// Blueprint: | `ShellCommandArgs.swift` | Declared arguments for `ShellCommandArgs` |

protocol ShellCommandArgs: DoorArgs {
    var cmd: String { get }
    var cwd: String? { get }
    var timeoutSeconds: Int? { get }
}
