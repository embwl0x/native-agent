import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
import CoreGraphics
// Blueprint: | `MacControl+Settlement.swift` | Settlement retains output and unknown effects; refusal audit failures never invent acknowledgement |

extension MacControl {
    public struct AuditDidWrite: NotificationCenter.AsyncMessage {
        public typealias Subject = NSURL
        public let root: URL
    }

    func finishKnownOperationResult(
        _ executionResult: Result<MacControlResult, Error>,
        action: String,
        operationId: String,
        admissionID: UUID,
        stopCause: MacControlOperationStopCause?
    ) async throws -> MacControlResult {
        guard let operationStore else {
            return try executionResult.get()
        }
        let current = try await operationStore.record(operationId: operationId, admissionID: admissionID)
        if let current,
           current.state.isTerminal, current.terminalAt != nil {
            if current.state == .cancelAcknowledged, current.startedAt == nil {
                return Self.cancelledResult(action: action, record: current)
            }
            return Self.attachingOperation(try executionResult.get(), record: current)
        }

        switch executionResult {
        case .success(let result):
            let cancelled = MacAttentionActionPermission.Refusal.cancelled.rawValue
            if let stopCause, !result.ok,
               result.error == "gesture_cancelled" || result.error == cancelled || result.output.objectValue?["status"]?.stringValue == cancelled {
                let record = try await operationStore.settleStopped(operationId: operationId, admissionID: admissionID, cause: stopCause)
                return record.state == .timedOut ? Self.timeoutResult(action: action, record: record, retaining: result)
                    : Self.attachingOperation(result, record: record)
            }
            if action == "notify", result.operationState == .outcomeUnknown {
                let record = try await operationStore.transition(
                    operationId: operationId, to: .outcomeUnknown, verification: .unverified,
                    expectedNextEvidence: "Wait for the original notification's Mac receipt before asking for another banner.",
                    outcomeCode: result.error, admissionID: admissionID, notificationIdentifier: result.output.objectValue?["notificationId"]?.stringValue,
                    settlingActualExit: true)
                return Self.attachingOperation(result, record: record)
            }
            if Self.resultTimedOut(result) {
                let record = try await operationStore.transition(
                    operationId: operationId,
                    to: .timedOut,
                    verification: .failed,
                    expectedNextEvidence: nil,
                    outcomeCode: "timeout", admissionID: admissionID, settlingActualExit: true
                )
                return Self.attachingOperation(result, record: record)
            }
            let verification = Self.verificationState(action: action, result: result)
            let record = try await operationStore.transition(
                operationId: operationId,
                to: result.ok ? .completed : .failed,
                verification: verification,
                expectedNextEvidence: result.ok && verification != .satisfied
                    ? "Separate observation of intended effect"
                    : nil,
                outcomeCode: Self.exitOutcomeCode(result) ?? (result.ok ? "completed" : "handler_failed"),
                receiptCompletion: result.completion, admissionID: admissionID, settlingActualExit: true
            )
            return Self.attachingOperation(result, record: record)

        case .failure(let error):
            if error is OperationWaitBudget.Exceeded {
                let record = try await operationStore.transition(operationId: operationId,
                    to: .outcomeUnknown, verification: .unverified,
                    expectedNextEvidence: "Inspect the affected app before another action",
                    outcomeCode: MacControlOperationStopCause.deadline.rawValue, admissionID: admissionID, settlingActualExit: true)
                return Self.attachingOperation(Self.deadlineResult(action: action), record: record)
            }
            if let incomplete = error as? ProcessRunIOFailure {
                let record = try await operationStore.transition(
                    operationId: operationId, to: .outcomeUnknown, verification: .unverified,
                    expectedNextEvidence: "Inspect the affected system before another command",
                    outcomeCode: "process_io_incomplete", admissionID: admissionID, settlingActualExit: true)
                return Self.attachingOperation(MacControlResult(ok: false, action: action,
                    output: .object([
                        "status": .string("process_io_incomplete"), "effects": .string("unknown"),
                        "stdout": .string(incomplete.result.stdout), "stderr": .string(incomplete.result.stderr),
                        "stdout_truncated": .bool(incomplete.result.stdoutTruncated),
                        "stderr_truncated": .bool(incomplete.result.stderrTruncated),
                        "exit_code": .int(Int64(incomplete.result.exitCode)),
                        "timed_out": .bool(incomplete.result.timedOut),
                        "channel_errors": .array(incomplete.channels.map(JSONValue.string)),
                        "message": .string(incomplete.localizedDescription)
                    ]), error: "process_io_incomplete", durationMs: 0), record: record)
            }
            let scriptStop = error as? AppleScriptExecution.ScriptStopped
            if error is CancellationError || error is ProcessRunCancellation || scriptStop != nil {
                let produced = (error as? ProcessRunCancellation).map { stopped in
                    MacControlResult(ok: false, action: action, output: .object([
                        "stdout": .string(stopped.result.stdout), "stderr": .string(stopped.result.stderr),
                        "stdout_truncated": .bool(stopped.result.stdoutTruncated),
                        "stderr_truncated": .bool(stopped.result.stderrTruncated),
                        "exit_code": .int(Int64(stopped.result.exitCode)),
                        "cancelled": .bool(true), "timed_out": .bool(stopped.result.timedOut),
                        "channel_errors": .array(stopped.channels.map(JSONValue.string))
                    ]), error: "process_cancelled", durationMs: 0)
                } ?? scriptStop?.result
                let record = try await operationStore.settleStopped(operationId: operationId, admissionID: admissionID, cause: stopCause)
                if let produced { return Self.attachingOperation(produced, record: record) }
                return record.state == .timedOut ? Self.timeoutResult(action: action, record: record)
                    : Self.cancelledResult(action: action, record: record)
            }
            let record = try await operationStore.transition(
                operationId: operationId,
                to: .failed,
                verification: .failed,
                expectedNextEvidence: nil,
                outcomeCode: "execution_failed", admissionID: admissionID, settlingActualExit: true
            )
            return Self.attachingOperation(MacControlResult(ok: false, action: action,
                output: .object(["status": .string("execution_failed"), "message": .string(error.localizedDescription)]),
                error: error.localizedDescription, durationMs: 0), record: record)
        }
    }


    func emitBlockedAudit(
        action: String,
        category: String,
        reason: String,
        trigger: String,
        policy _: MacControlPolicy,
        body _: [String: JSONValue],
        turn: Turn
    ) async {
        guard let auditDataRoot else { return }
        let at = now()
        let receipt = JSONValue.object([
            "id": .string(UUID().uuidString.lowercased()),
            "method": .string(action),
            "category": .string(category),
            "trigger": .string(trigger),
            "executed_at": .string(NativeTimestampFormat.plainZulu(at)),
            "blocked": .bool(true),
            "block_reason": .string(reason),
        ])
        do {
            try await ExperienceStore.at(auditDataRoot).note([
                .init(source: "mac", at: at, subject: turn.id, kind: "mac.act.audit", row: try receipt.serializedData(pretty: false))
            ])
            NotificationCenter.default.post(AuditDidWrite(root: auditDataRoot), subject: auditDataRoot as NSURL)
        } catch {
            nativeLog("MacControl.audit: refusal record failed (%@)",
                String(error.localizedDescription.prefix(512)))
        }
    }
}
