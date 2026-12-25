import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import ProviderRouting
import DeskCore
import Synchronization
import MacNerves
// Blueprint: | `ToolLoopSupport.swift` | `ToolLoopTraceObservation`: retained loop evidence |

final class ToolLoopTraceObservation: Sendable {
    private let state = Mutex<(payload: [String: JSONValue], dispatches: [TurnEngineResult.ToolDispatchRecord], prose: String)>(([:], [], ""))

    func record(_ counters: TurnEngineResult.LoopCounters, dispatches: [TurnEngineResult.ToolDispatchRecord], reply: String) {
        state.withLock {
            $0.payload = counters.tracePayload
            $0.payload.merge(Self.toolCounts(dispatches), uniquingKeysWith: { _, new in new })
            $0.dispatches = dispatches
            $0.prose = reply
        }
    }

    var partialReply: String { state.withLock { $0.prose } }
    var toolDispatches: [TurnEngineResult.ToolDispatchRecord] { state.withLock { $0.dispatches } }
    var tracePayload: [String: JSONValue] { state.withLock { $0.payload } }

    static func toolCounts(_ dispatches: [TurnEngineResult.ToolDispatchRecord]) -> [String: JSONValue] {
        var attempts: Int64 = 0, failed: Int64 = 0, skipped: Int64 = 0
        for dispatch in dispatches {
            switch attempt(dispatch.result) {
            case .skipped: skipped += 1
            case .waiting: break
            case .ran: attempts += 1
            case .failed:
                attempts += 1
                failed += 1
            }
        }
        return ["toolAttemptCount": .int(attempts), "failedToolAttemptCount": .int(failed), "skippedToolSlotCount": .int(skipped)]
    }

    enum Attempt { case skipped, waiting, ran, failed }

    static func attempt(_ output: JSONValue) -> Attempt {
        if ChatToolOutcome.neverRan(output) { return .skipped }
        let verdict = ToolResult(output).outcome
        if ChatToolOutcome.isWaitingOnPerson(output, verdict: verdict) { return .waiting }
        return [.failed, .refused, .timeout].contains(verdict) ? .failed : .ran
    }
}
extension TurnEngineResult.LoopCounters {
    init(restoring log: [JSONValue]) {
        emptyReplyRoundCount = log.count { row in
            guard case .object(let event)? = row.objectValue?["event"] else { return false }
            return event["type"] == .string("provider_failure") && event["code"] == .string("provider_empty_completion")
        }
    }

    var tracePayload: [String: JSONValue] {
        [
            "failedProviderAttemptCount": .int(Int64(failedProviderAttemptCount)),
            "providerRoundCount": .int(Int64(providerRoundCount)),
            "toolRoundCount": .int(Int64(toolRoundCount)),
            "roundsAfterToolFailureCount": .int(Int64(roundsAfterToolFailureCount)),
            "protocolViolationRoundCount": .int(Int64(protocolViolationRoundCount)),
            "emptyReplyRoundCount": .int(Int64(emptyReplyRoundCount)),
        ]
    }
}
