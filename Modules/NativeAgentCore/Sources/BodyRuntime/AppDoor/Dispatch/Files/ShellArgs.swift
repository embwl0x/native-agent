import MindCore
import PersistenceCore
// Blueprint: | `ShellArgs.swift` | Launch a command or follow its run in either shell, keeping the positional launch arguments first |

enum ShellArgs: DoorArgs {
    case launch(String, String?, Int?)
    case follow(String, stop: Bool)

    static let cmdField = DoorFieldDescriptor.string("cmd", "Command line passed with -c.")
    static let cwdField = DoorFieldDescriptor.string("cwd", "Folder or project://Name. Relative paths start in the workspace. Protected paths stay denied.")
    static let timeoutSecondsField = DoorFieldDescriptor.int("timeout_seconds", "Chat waits up to \(BodyCommands.chatWait)s. Scripts wait 1–600s (default 120). Work continues.")
    static let runField = DoorFieldDescriptor.string("run_id", "Read live output in this conversation.")
    static let stopField = DoorFieldDescriptor.bool("stop", "Stop this run.")
    static let doorFields = [cmdField, cwdField, timeoutSecondsField, runField, stopField]
    static let parameters: [DoorActionArguments.Field] = [
        .optional(cmdField.name), .optional(cwdField.name), .optional(timeoutSecondsField.name, .integer),
        .optional(runField.name), .optional(stopField.name, .boolean)
    ]
    static let rootSchemaConstraints: [String: JSONValue] = [
        "anyOf": .array([
            DoorActionArguments.Way("", [cmdField.name], without: [runField.name, stopField.name]).rule,
            DoorActionArguments.Way("", [runField.name], without: [cmdField.name, cwdField.name, timeoutSecondsField.name]).rule
        ])
    ]

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        let cmd = try door.string(Self.cmdField)
        let cwd = try door.string(Self.cwdField)
        let timeout = try door.int(Self.timeoutSecondsField)
        let run = try door.string(Self.runField)
        let stop = try door.bool(Self.stopField)
        if let cmd, run == nil, stop == nil { self = .launch(cmd, cwd, timeout) }
        else if let run, !run.isEmpty, cmd == nil, cwd == nil, timeout == nil { self = .follow(run, stop: stop == true) }
        else { throw DoorDecodeError(path: door.path, accepted: "cmd with optional cwd and timeout_seconds, or run_id with optional stop") }
    }
}
