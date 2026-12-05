import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `SwiftNativeMacControl+OperationReceipts.swift` | Stored Mac operation settlement, replay, timeout and cancellation receipts |

extension SwiftNativeMacControl {
    /// A failed lifecycle write is its own failure, never permission to erase what the completed body produced. The raw outcome stays attached here.
    static func settlementFailure(_ error: Error, body: Result<MacControlResult, Error>,
                                  action: String, operationId: String, context: MacOperationContext) -> MacControlResult {
        var output: [String: JSONValue] = ["status": .string("settlement_failed"),
            "effects": .string("unknown"), "settlement_error": .string(error.localizedDescription)]
        switch body {
        case .success(let result): output["body_result"] = result.toJSON(readContent: context.readContent)
        case .failure(let stopped as AppleScriptExecution.ScriptStopped):
            output["body_result"] = stopped.result.toJSON(readContent: context.readContent)
        case .failure(let bodyError):
            output["body_error"] = .string(bodyError.localizedDescription)
            let produced: ProcessRunResult?
            if let stopped = bodyError as? ProcessRunCancellation { produced = stopped.result }
            else if let incomplete = bodyError as? ProcessRunIOFailure { produced = incomplete.result }
            else { produced = nil }
            if let produced {
                output["stdout"] = .string(produced.stdout)
                output["stderr"] = .string(produced.stderr)
                output["stdout_truncated"] = .bool(produced.stdoutTruncated)
                output["stderr_truncated"] = .bool(produced.stderrTruncated)
                output["exit_code"] = .int(Int64(produced.exitCode))
                output["timed_out"] = .bool(produced.timedOut)
            }
        }
        return MacControlResult(ok: false, action: action, output: .object(output),
            error: "mac_operation_settlement_failed", durationMs: 0, operationId: operationId,
            verification: .unverified)
    }

    public static func deadlineResult(action: String) -> MacControlResult {
        MacControlResult(ok: false, action: action, output: .object([
            "status": .string("timed_out"), "timed_out": .bool(true),
            "effects": .string("unknown"), "verification": .string("unverified"),
            "detail": .string("""
                The tool call timed out and cancellation was requested. Earlier input or changes may have reached the app; completion was not verified. \
                Inspect the affected app before another action.
                """)
        ]), error: "Mac Control tool-call deadline exceeded", durationMs: 0,
            httpStatus: 408, verification: .unverified)
    }

    static func attachingOperation(
        _ result: MacControlResult,
        record: MacControlOperationRecord
    ) -> MacControlResult {
        MacControlResult(
            ok: result.ok,
            action: result.action,
            output: result.output,
            error: result.error,
            durationMs: result.durationMs,
            httpStatus: result.httpStatus,
            operationId: record.operationId,
            operationState: record.state,
            verification: record.verification,
            nativePage: result.nativePage
        )
    }

    static func replayResult(_ record: MacControlOperationRecord) -> MacControlResult {
        let ok = record.state == .completed
        let status: Int?
        switch record.state {
        case .blocked, .refused: status = 403
        case .timedOut: status = 408
        case .outcomeUnknown: status = 409
        case .failed: status = 500
        default: status = nil
        }
        return MacControlResult(
            ok: ok,
            action: record.action,
            output: .object([
                "status": .string("idempotent_replay"),
                "operation_state": .string(record.state.rawValue),
                "result_available": .bool(false),
            ]),
            error: ok ? nil : record.outcomeCode,
            durationMs: 0,
            httpStatus: status,
            operationId: record.operationId,
            operationState: record.state,
            verification: record.verification
        )
    }

    static func unknownResult(
        action: String,
        record: MacControlOperationRecord
    ) -> MacControlResult {
        let cause: String
        switch record.outcomeCode {
        case "restart_interrupted": cause = "NativeAgent restarted before the action's external effect could be verified."
        case "deadline_effect_unknown": cause = "The action's time limit expired before its external effect could be verified."
        case "cancel_effect_unknown": cause = "Cancellation was requested before the action's external effect could be verified."
        default: cause = "The action's external effect could not be verified."
        }
        return MacControlResult(
            ok: false,
            action: action,
            output: .object([
                "status": .string("outcome_unknown"),
                "retryable": .bool(false),
                "reason": .string(record.outcomeCode ?? "mac_action_result_unavailable"),
                "effects": .string("unknown"),
                "detail": .string("Outcome unknown. " + cause),
                "remedy": Repair.reconcile(
                    instruction: """
                        Inspect the affected app from the original request before another action; name it in mac.look args.app if it is not in front.
                        """,
                    nextCall: .object(["tool": .string("app"), "input": .object([
                        "action": .string("mac.look"), "args": .object([:]),
                    ])])),
            ]),
            error: record.outcomeCode ?? "mac_action_result_unavailable",
            durationMs: 0,
            httpStatus: 409,
            operationId: record.operationId,
            operationState: record.state,
            verification: record.verification
        )
    }

    static func cancelledResult(
        action: String,
        record: MacControlOperationRecord
    ) -> MacControlResult {
        MacControlResult(
            ok: false,
            action: action,
            output: .object(["status": .string("cancel_acknowledged")]),
            error: "cancelled",
            durationMs: 0,
            operationId: record.operationId,
            operationState: record.state,
            verification: record.verification
        )
    }

    static func timeoutResult(
        action: String,
        record: MacControlOperationRecord
    ) -> MacControlResult {
        MacControlResult(
            ok: false,
            action: action,
            output: .object([
                "status": .string("timed_out"),
                "timed_out": .bool(true),
            ]),
            error: "Mac Control deadline exceeded",
            durationMs: 0,
            httpStatus: 408,
            operationId: record.operationId,
            operationState: record.state,
            verification: record.verification
        )
    }

    static func resultTimedOut(_ result: MacControlResult) -> Bool {
        JSONValue.boolOrFalse(result.output.objectValue?["timed_out"])
    }

    static func exitOutcomeCode(_ result: MacControlResult) -> String? {
        guard case .object(let object) = result.output,
              case .int(let exit)? = object["exit_code"] else { return nil }
        return "exit_\(exit)"
    }

    static func verificationState(
        action: String,
        result: MacControlResult
    ) -> MotorVerificationState {
        if let verification = result.verification { return verification }
        if resultTimedOut(result) || !result.ok { return .failed }
        if case .object(let object) = result.output,
           case .bool(let verified)? = object["verified"] {
            return verified ? .satisfied : .unverified
        }
        switch action {
        case "file/read", "file/list", "spotlight",
             "view", "look", "menu", "clipboard_read", "read":
            return .satisfied
        // Posting input or rereading a control does not verify the intended effect. An explicit verified flag (including clipboard write read-back) is
        // handled above, before this default classification.
        case "notify", "file/write", "file/move", "file/trash", "focus_app", "quit_app",
             "applescript", "shell", "keystroke", "click", "ax_act", "hand",
             "menu_press", "act":
            return .unverified
        default:
            return .notRequired
        }
    }

}
