import Foundation
import DeskCore
import MacNerves
import MindCore
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `KnowHow+Miss.swift` | The one reading of a call that did not go through: its act, its code and what was written in it, for the door's own call, a batch's steps and a script's inner calls alike; what waits for the person, is theirs to decide, was held, was not offered or was a preview is none. The act's record, a hand's offer and the lesson told after a failure all read it here |

extension KnowHow {
    struct Miss: Sendable {
        let failure: Failure
        let words: String
    }

    static func missed(_ receipt: JSONValue) -> String? {
        let reply = ToolResult(receipt), fields = receipt.objectValue ?? [:]
        guard !reply.said("preview"), fields["execution"] != .string("preview"),
              fields["held_for_results"] != .bool(true), fields["not_offered"] != .bool(true), !Hand.personDecides(receipt),
              ChatToolDispatchTracer.terminalStatus(receipt, verdict: reply.outcome) == "failed" else { return nil }
        return ["failure_code", "code", "reason"].lazy.compactMap { fields[$0]?.nonblankString }
            .first { $0.range(of: #"\A[a-zA-Z0-9_.-]{1,80}\z"#, options: .regularExpression) != nil } ?? ExperienceStore.unlabelledFailure
    }

    static func misses(in records: some Sequence<ToolDispatchRecord>) -> [Miss] {
        var misses: [Miss] = []
        func add(_ name: String?, _ code: String, _ written: [String]) {
            guard let act = name.map(ToolNameAliases.actionKey), !act.isEmpty else { return }
            let failure = Failure(act: act, code: code)
            guard !misses.contains(where: { $0.failure == failure }) else { return }
            misses.append(Miss(failure: failure, words: String(([act, code] + written).joined(separator: "\n").prefix(TurnEngine.momentCharacters))))
        }
        func take(_ tool: String, _ input: [String: JSONValue], _ receipt: JSONValue) {
            guard !ChatToolDispatchTracer.isPreview(tool: tool, input: input) else { return }
            let fields = receipt.objectValue ?? [:]
            if tool == "app", let rows = fields["receipts"]?.arrayValue {
                let steps = input["actions"]?.arrayValue ?? []
                for row in rows {
                    let sent = ReceiptSteps.request(row.objectValue?["step"], in: steps)
                    take(tool, sent.map(ToolNameAliases.normalizedBatchStep) ?? [:], row)
                }
            } else if tool == "app", let script = input["script"]?.stringValue {
                let lines = script.split(separator: "\n", omittingEmptySubsequences: false)
                for row in fields["calls"]?.arrayValue ?? [] {
                    guard let call = row.objectValue, call["status"] == .string("failed"), let code = missed(row) else { continue }
                    let at = Int(call["line"]?.integerValue ?? 0) - 1
                    add(call["call"]?.stringValue, code, [call["detail"]?.stringValue ?? "", lines.indices.contains(at) ? String(lines[at]) : ""])
                }
            } else if let code = missed(receipt) {
                let call = tool == "app" ? ToolNameAliases.doorCall(tool, input) : input
                let named = tool == "app" ? (fields["action"] ?? call["action"])?.stringValue : ToolNameAliases.appAction(tool, input: input)
                let args = tool == "app" ? call["args"]?.objectValue ?? [:] : call
                add(named, code, [ChatToolOutcome.explanation(receipt) ?? ""] + TurnEngine.argumentLines(.object(args)))
            }
        }
        for record in records { take(ToolNameAliases.canonical(record.name), record.input, record.result) }
        return misses
    }
}
