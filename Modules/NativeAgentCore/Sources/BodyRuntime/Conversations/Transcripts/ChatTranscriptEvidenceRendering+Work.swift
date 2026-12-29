import Foundation
import MacNerves
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ChatTranscriptEvidenceRendering+Work.swift` | `Work` folds proved changes, the finding echoed in the answer, failures, missing evidence and steps never started into the line that opens a settled moment |

extension ChatTranscriptEvidenceRendering {
    struct Work: Sendable {
        private var changed: [String] = []
        private var open: [String] = []
        private var skipped: [String] = []
        private var read = 0
        private var unlisted = 0
        private var finding: Finding?

        var leftNothing: Bool { changed.isEmpty && open.isEmpty && skipped.isEmpty && unlisted == 0 }
        var heldBytes: Int { 160 + (finding?.words.heldBytes ?? 0) + (changed + open + skipped).reduce(0) { $0 + $1.heldBytes } }

        init(_ calls: [Work], closing: String?) {
            for call in calls {
                changed += call.changed
                open += call.open
                skipped += call.skipped
                read += call.read
                unlisted += call.unlisted
            }
            guard changed.isEmpty else { return }
            let choices = calls.compactMap(\.finding)
            if choices.count > 1, let closing {
                let terms = Set(HistoryPassages.terms(String(closing.prefix(4_000))))
                var best = -1
                for choice in choices {
                    let score = choice.score(in: terms)
                    if score >= best { best = score; finding = choice }
                }
            } else {
                for choice in choices { keep(choice) }
            }
        }

        var words: String? { said(details: true) }
        var counts: String? { said(details: false) }
        var settled: String? { said(details: true, settled: true) }

        private func said(details: Bool, settled: Bool = false) -> String? {
            func list(_ names: [String], limit: Int) -> String {
                let all = Self.counted(names)
                guard settled, all.count > limit else { return all }
                return String(all.prefix(limit - 1)) + "…"
            }
            var parts: [String] = []
            if !changed.isEmpty { parts.append("changed " + (details ? list(changed, limit: 160) : String(changed.count))) }
            if details, changed.isEmpty, let finding {
                let observed = (read > 1 ? "\(read) reads · " : "") + finding.words
                parts.append(observed.count > 96 ? String(observed.prefix(95)) + "…" : observed)
            } else if read > 0 { parts.append("read \(read)") }
            if !open.isEmpty { parts.append(details ? list(open, limit: 240) : "\(open.count) failed or open") }
            if !skipped.isEmpty { parts.append("not run " + (details ? list(skipped, limit: 80) : String(skipped.count))) }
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

        init(content: String, metadata: [String: JSONValue]?) {
            self = ChatTranscriptEvidenceRendering.historicalReceipt(content: content, metadata: metadata).work
        }

        init(call: String, given: ReceiptSteps.Fields, answer: ReceiptSteps.Fields, steps: ReceiptSteps?, halted: String?) {
            let sources = WhoseWords.labels(answer[WhoseWords.key])
            if let steps {
                for step in steps.rows { take(step, sources: sources) }
                unlisted = steps.omitted
                let stop = halted ?? (answer["effects"] == .string("unknown") ? "effect unknown" : nil)
                if let halted = stop, open.isEmpty || call == "app script" {
                    let reason = (answer["reason"] ?? answer["error"]).map(ChatTranscriptEvidenceRendering.receiptValue)
                    open.append(Self.line(call + " " + halted + (reason.map { " (" + $0 + ")" } ?? ""), 320))
                } else if steps.rows.isEmpty && unlisted == 0 {
                    let emptyScript = call == "app script" && (answer["calls"] == .array([]) || answer["ops"] == .array([]))
                    if !emptyScript || answer["effects"] == .string("occurred") { open.append(call + " unknown") }
                }
                if call == "app script", stop == nil, open.isEmpty, changed.isEmpty, let returned = answer["returned"], returned != .null {
                    let subject = steps.rows.count == 1 ? Finding.target(steps.rows[0]) : call
                    let fact = Finding.headline(returned) ?? ChatTranscriptEvidenceRendering.brief(returned, besides: [:])
                    keep(Finding(subject, fact: fact, sources: sources))
                } else if finding == nil, open.isEmpty, changed.isEmpty, skipped.isEmpty {
                    keep(Finding(call, fact: ActCame(in: answer)?.words, sources: sources))
                }
                return
            }
            let action = call.hasPrefix("app ") ? String(call.dropFirst(4)) : call
            var args = given["args"]?.objectValue ?? given
            if given["preview"] == .bool(true) { args["preview"] = .bool(true) }
            let step = ReceiptSteps.Step(action, args: args, fields: answer)
            take(step, sources: sources)
            if halted != nil { finding = nil }
            if let halted, open.isEmpty && !step.skipped { open.append(Self.line(step.named + " " + halted, 320)) }
        }

        private mutating func take(_ step: ReceiptSteps.Step, sources: [String]) {
            if step.read { read += 1 }
            if !step.changed, !step.skipped, step.issue == nil { keep(Finding(step, sources: sources)) }
            let number = step.n.map { "#\($0) " } ?? ""
            if step.skipped { skipped.append(number + Self.line(step.call, 120)) }
            if step.changed { changed.append(step.named) }
            if let issue = step.issue { open.append(number + Self.line(Finding.target(step), 120) + " " + Self.line(issue, 200)) }
        }

        private mutating func keep(_ next: Finding) {
            if next.fact != nil || finding?.fact == nil { finding = next }
        }

        static func line(_ text: String, _ limit: Int) -> String {
            SessionHistoryPromptRenderer.cap(SessionHistoryPromptRenderer.normalize(text), limit)
        }
    }
}
