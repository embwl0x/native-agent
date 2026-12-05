import SenseCore
import MacNerves
import Foundation
import PersistenceCore
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `AppToolExecutor+DoorScript.swift` | Enter the gated script runner |

extension AppToolExecutor {
    static func previewApproval(_ value: JSONValue, preview: Bool) -> JSONValue {
        guard preview, case .object(var fields) = value else { return value }
        if fields["status"] == .string("preview") || fields["execution"] != .string("not_run") {
            fields["execution"] = .string("preview")
        } else if fields["would_refuse"] == nil {
            fields["would_refuse"] = fields["reason"] ?? fields["failure_code"]
        }
        fields["effects"] = .string("none")
        if fields["would_card"] == nil { fields["would_card"] = .bool(false) }
        fields["approver"] = fields["would_card"] == .bool(true) ? .string("owner") : .null
        return .object(fields)
    }
    @MainActor
    func doorScript(_ source: String, input: [String: JSONValue], surface: String, turn: Turn, execution: AppActionExecution) async -> JSONValue {
        guard let perform = execution.perform else {
            return Self.doorRefusal("door_unavailable",
                "This call did not come from inside a chat turn, so it has no gate to pass. Nothing ran.",
                remedy: "correct_arguments", "Call app from inside a chat turn; this caller cannot bind a chat by supplying a session id.")
        }
        let session = input["__session_id"]
        let preview = input["preview"] == .bool(true)
        let turn = preview ? turn.with(\.doorPreview, .program("script")) : turn
        let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
        var scriptExecution = execution
        scriptExecution.notesSnapshot = DoorNotesSnapshot()
        let heldExecution = scriptExecution
        return await AppScriptRunner.run(source: source, preview: preview, dataRoot: root, jobStore: agentJobs.store, surface: surface, turn: turn, execution: heldExecution) { call,
            callTurn, callExecution in
            var call = call
            if let session { call["__session_id"] = session }
            do {
                let result = try await perform("app", call, callTurn, callExecution)
                if preview || call["preview"] == .bool(true) { return result }
                return try await SwiftNativeTurnEngine.followDeterminedRead(result, isError: false,
                    asked: "app", input: call, turn: callTurn, cancelFlagPath: callTurn.cancelFlagPath) { input, _ in
                        try await TurnTraceContext.$automaticOrigin.withValue("body") {
                            try await perform("app", input, callTurn, callExecution)
                        }
                    }.0
            } catch { return ChatToolOutcome.failure(error: error, tool: "app") }
        }
    }
}
