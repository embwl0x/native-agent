import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ChatTranscriptEvidenceRendering+Work.swift` | `Work` folds proved changes, reads, failures, missing evidence and steps never started into the line that opens a settled moment |

extension ChatTranscriptEvidenceRendering {
    struct Work: Sendable {
        private var changed: [String] = []
        private var open: [String] = []
        private var skipped: [String] = []
        private var read = 0
        private var unlisted = 0

        var leftNothing: Bool { changed.isEmpty && open.isEmpty && skipped.isEmpty && unlisted == 0 }
        var heldBytes: Int { 128 + (changed + open + skipped).reduce(0) { $0 + $1.heldBytes } }

        static func + (one: Work, other: Work) -> Work {
            var sum = one
            sum.changed += other.changed
            sum.open += other.open
            sum.skipped += other.skipped
            sum.read += other.read
            sum.unlisted += other.unlisted
            return sum
        }

        var words: String? { said(details: true) }
        var counts: String? { said(details: false) }

        private func said(details: Bool) -> String? {
            var parts: [String] = []
            if !changed.isEmpty { parts.append("changed " + (details ? Self.counted(changed) : String(changed.count))) }
            if read > 0 { parts.append("read \(read)") }
            if !open.isEmpty { parts.append(details ? Self.counted(open) : "\(open.count) failed or open") }
            if !skipped.isEmpty { parts.append("not run " + (details ? Self.counted(skipped) : String(skipped.count))) }
            if unlisted > 0 { parts.append("\(unlisted) unlisted, outcome unknown") }
            return parts.isEmpty ? nil : parts.joined(separator: "; ")
        }

        private static func counted(_ names: [String]) -> String {
            var order: [String] = [], counts: [String: Int] = [:]
            for name in names {
                if counts[name] == nil { order.append(name) }
                counts[name, default: 0] += 1
            }
            return order.map { (counts[$0] ?? 1) == 1 ? $0 : $0 + " x\(counts[$0] ?? 1)" }.joined(separator: ", ")
        }

        init() {}

        init(content: String, metadata: [String: JSONValue]?) {
            self = ChatTranscriptEvidenceRendering.historicalReceipt(content: content, metadata: metadata).work
        }

        init(call: String, given: ReceiptSteps.Fields, answer: ReceiptSteps.Fields, steps: ReceiptSteps?, halted: String?) {
            if let steps {
                for step in steps.rows { take(step) }
                unlisted = steps.omitted
                let stop = halted ?? (answer["effects"] == .string("unknown") ? "effect unknown" : nil)
                if let halted = stop, open.isEmpty || call == "app script" {
                    let reason = (answer["reason"] ?? answer["error"]).map(ChatTranscriptEvidenceRendering.receiptValue)
                    open.append(Self.line(call + " " + halted + (reason.map { " (" + $0 + ")" } ?? ""), 320))
                } else if steps.rows.isEmpty && unlisted == 0 {
                    let emptyScript = call == "app script" && (answer["calls"] == .array([]) || answer["ops"] == .array([]))
                    if !emptyScript || answer["effects"] == .string("occurred") { open.append(call + " unknown") }
                }
                return
            }
            let action = call.hasPrefix("app ") ? String(call.dropFirst(4)) : call
            let step = ReceiptSteps.Step(action, args: given["args"]?.objectValue ?? given, fields: answer)
            take(step)
            if let halted, open.isEmpty && !step.skipped { open.append(Self.line(step.named + " " + halted, 320)) }
        }

        private mutating func take(_ step: ReceiptSteps.Step) {
            if step.read { read += 1 }
            let number = step.n.map { "#\($0) " } ?? ""
            if step.skipped { skipped.append(number + Self.line(step.call, 120)) }
            if step.changed { changed.append(step.named) }
            if let issue = step.issue { open.append(number + Self.line(step.named, 160) + " " + Self.line(issue, 200)) }
        }

        static func line(_ text: String, _ limit: Int) -> String {
            SessionHistoryPromptRenderer.cap(SessionHistoryPromptRenderer.normalize(text), limit)
        }
    }
}
