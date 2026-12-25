import MacNerves
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ProcessRun.swift` | `ProcessRun`: a command, a patch or a package run on this Mac, ended or still going; what a handed-over install or restart answers |

struct ProcessRun: DoorThing {
    static let kind = "run"
    static let identity = "run_id"

    var stdout: String?
    var stderr: String?
    var exitCode: Int?
    var signal: Int?
    var timedOut: Bool?
    var summary: String?
    var detail: String?
    var changedFiles: [String]?
    var stdoutSoFar: String?
    var stderrSoFar: String?
    var processes: [String]?
    var waitedSeconds: Int?
    var cwd: String
    var truncated: Bool?
    var compatRewrites: [String]?
    var patchFormat: String?
    var runId: String
    var tool: String
    var durationMs: Int?
    var timeoutSecondsEffective: Int?
    var ran: Bool
    var sandboxed: Bool?
    var sandboxMode: String?
    var swiftpmSandboxDisabled: Bool?
    var auditPath: String?
    var auditError: String?

    static func underWay(_ reply: ToolResult) -> Bool {
        guard reply.said("running"), let fields = reply.payload.objectValue else { return false }
        return fields["ran"] == .bool(true) && fields[identity]?.stringValue != nil && fields["waited_seconds"] != nil
    }

    func told(status: String, _ receipt: [String: JSONValue] = [:]) -> JSONValue {
        do { return try answer(status: status, receipt) }
        catch { return ChatToolOutcome.failure(error: error, tool: tool, effects: ran ? ToolFailureError.Effects.unknown : ToolFailureError.Effects.none) }
    }
}

struct AppLaunchPending: DoorAnswer {
    let note: String
    let runId: String
    let auditPath: String
    var logPath: String?
    var scriptPath: String?
    var pid: Int?
    var startDelaySeconds: Double?
}
