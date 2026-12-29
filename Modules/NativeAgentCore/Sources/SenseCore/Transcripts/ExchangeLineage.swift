import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ExchangeLineage.swift` | One conversation's delivery receipts, answer traces and replacement runs. The receiving turn stays the one that heard the message even when another turn replaces the answer |

package struct ExchangeLineage: Sendable {
    package struct Receipt: Sendable {
        package static let key = "receivedBy"
        package let run: String
        package let turn: String
        package let request: String?
        package let context: String?
        package let confirmed: String?

        package init?(_ metadata: [String: JSONValue]) {
            guard let fields = metadata[Self.key]?.objectValue,
                  let run = fields["run"]?.stringValue, !run.isEmpty,
                  let turn = fields["turn"]?.stringValue, !turn.isEmpty else { return nil }
            self.run = run
            self.turn = turn
            request = fields["request"]?.stringValue
            context = fields["context"]?.stringValue
            confirmed = fields["confirmed"]?.stringValue
        }
    }

    private var receivers: [String: String] = [:]
    private var questions: [String: String] = [:]
    private var readers: [String: Set<String>] = [:]
    private var traces: [String: Set<String>] = [:]
    private var disputed: Set<String> = []

    package init() {}

    package mutating func admit(run: String, role: String, metadata: [String: JSONValue]) {
        guard !run.isEmpty, metadata["awaitingConsumption"] != .bool(true) else { return }
        if role == "user", metadata[Receipt.key] != nil {
            guard let receipt = Receipt(metadata) else { disputed.insert(run); return }
            readers[receipt.run, default: []].insert(receipt.turn)
            if let prior = receivers.updateValue(receipt.run, forKey: run), prior != receipt.run { disputed.insert(run) }
        }
        if role == "assistant" {
            if let trace = metadata["turnTraceId"]?.stringValue, !trace.isEmpty { traces[run, default: []].insert(trace) }
            guard let question = metadata["questionRunId"]?.stringValue, !question.isEmpty else { return }
            let earlier = metadata["earlierRunIds"]?.arrayValue?.compactMap(\.stringValue) ?? []
            for answering in [run] + earlier where answering != question {
                if let prior = questions.updateValue(question, forKey: answering), prior != question { disputed.insert(answering) }
            }
        }
    }

    package func exchange(_ run: String) -> String {
        guard !disputed.contains(run) else { return run }
        let receiver = receivers[run] ?? run
        guard !disputed.contains(receiver) else { return run }
        return questions[receiver] ?? receiver
    }

    package func turn(run: String, role: String, metadata: [String: JSONValue]) -> String? {
        guard !disputed.contains(run), metadata["awaitingConsumption"] != .bool(true) else { return nil }
        if role == "assistant" { return metadata["turnTraceId"]?.stringValue?.trimmedNonEmpty }
        guard role == "user" else { return nil }
        if let delivery = Receipt(metadata) { return delivery.turn }
        let recorded = (readers[run] ?? []).union(traces[run] ?? [])
        return recorded.count == 1 ? recorded.first : nil
    }
}
