import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `AgentJobs+Spend.swift` | An own line's turn from its admission record and what it has spent between its start and its end (or now while open), from the same recorded model calls `trace.usage` totals; withheld from a turn untrusted steering reaches; unknown stays absent |

extension AgentJobs {
    static func spent(_ job: AgentJob, reading turn: Turn, spend: Bool, dataRoot: URL, now: Date = Date()) async -> [String: JSONValue] {
        guard job.isOwn, !turn.untrustedSteering else { return [:] }
        let end: Date
        if !job.state.isTerminal { end = now } else if let ended = job.endedAt { end = ended } else { return [:] }
        let reader = TurnTraceRecentReader(dataRootOverride: dataRoot)
        var fields: [String: JSONValue] = [:]
        var spent: [String: JSONValue] = ["elapsed_seconds": .int(Int64(max(0, end.timeIntervalSince(job.startedAt))))]
        do {
            let admitted = try await reader.read(now: end, since: job.startedAt, kinds: ["turn.accepted"], sessionID: job.id,
                includeFirstRetainedAt: false)
            if let id = admitted.events.last?.turnId, !id.isEmpty, id != "unknown" {
                fields["turn"] = .string(id)
                spent["read_with"] = .object(["action": .string("trace.usage"), "args": .object(["by": .string("turn"), "turn_id": .string(id),
                    "since": .string(NativeTimestampFormat.fractionalZulu(job.startedAt))])])
            }
            if spend {
                let usage = try await reader.usage(since: job.startedAt, now: end, by: "turn", session: job.id).objectValue ?? [:]
                if usage["status"] == .string("ok"), let totals = usage["totals"]?.objectValue {
                    let missing = totals["missing_fields"]?.objectValue ?? [:]
                    spent["model_calls"] = totals["calls"]
                    for (field, metric) in [("input_tokens", "inputTokens"), ("output_tokens", "outputTokens"),
                                            ("cached_input_tokens", "cacheReadInputTokens")] where (missing[metric]?.integerValue ?? 0) == 0 {
                        spent[field] = totals[metric]
                    }
                }
            }
        } catch {
            spent["calls_unavailable"] = .string("Its recorded turn and model calls could not be read: \(error.localizedDescription)")
        }
        guard !turn.untrustedSteering else { return [:] }
        if spend { fields["spent"] = .object(spent) }
        return fields
    }
}
