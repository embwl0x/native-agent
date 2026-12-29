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
    private let state = Mutex<(counters: TurnEngineResult.LoopCounters?, dispatches: [TurnEngineResult.ToolDispatchRecord], prose: String)>((nil, [], ""))

    func record(_ counters: TurnEngineResult.LoopCounters, dispatches: [TurnEngineResult.ToolDispatchRecord], reply: String) {
        state.withLock { $0 = (counters, dispatches, reply) }
    }

    var partialReply: String { state.withLock { $0.prose } }
    var toolDispatches: [TurnEngineResult.ToolDispatchRecord] { state.withLock { $0.dispatches } }
    var tracePayload: [String: JSONValue] {
        let (counters, dispatches) = state.withLock { ($0.counters, $0.dispatches) }
        guard let counters else { return [:] }
        return counters.tracePayload.merging(Self.toolCounts(dispatches), uniquingKeysWith: { _, new in new })
    }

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
        for row in log.reversed() {
            if let streak = row.objectValue?["violations"]?.exactIntegerValue, streak >= 0 {
                protocolViolationStreak = streak
                break
            }
            if row.objectValue?["event"]?.objectValue?["type"] == .string("model") { break }
        }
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
