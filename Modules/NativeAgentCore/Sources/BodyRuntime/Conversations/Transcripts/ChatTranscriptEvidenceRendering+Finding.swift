import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ChatTranscriptEvidenceRendering+Finding.swift` | One redacted observation from a saved result, with room for both its subject and its finding. A preview, an empty answer and missing evidence say different things |

extension ChatTranscriptEvidenceRendering.Work {
    struct Finding: Sendable {
        let subject: String
        let fact: String?
        var words: String { subject + (fact ?? "result not recorded") }

        func score(in closing: Set<String>) -> Int {
            guard let fact else { return -1 }
            return Set(HistoryPassages.terms(fact)).intersection(closing).reduce(0) { score, term in
                score + (term.count >= 4 || term.contains(where: \.isNumber) ? term.count : 0)
            }
        }

        init(_ name: String, fact: String?, sources: [String]) {
            let quote = sources.isEmpty ? "" : " (quoted)"
            let prefix = Self.clip(name, 36) + quote + " → "
            subject = prefix
            self.fact = fact.flatMap { Self.clip($0, 80 - prefix.count).trimmedNonEmpty }
        }

        init(_ step: ReceiptSteps.Step, sources: [String]) {
            let fields = step.fields
            let preview = fields["status"] == .string("preview") || fields["execution"] == .string("preview")
                || fields["preview"] == .bool(true) || step.args["preview"] == .bool(true)
            let name = (preview ? "preview " : "") + Self.target(step)
            let fact = ActCame(in: fields)?.words ?? Self.headline(.object(fields))
            self.init(name, fact: fact, sources: sources)
        }

        private static func clip(_ text: String, _ limit: Int) -> String {
            let safe = SessionHistoryPromptRenderer.normalize(text)
            return safe.count > limit ? String(safe.prefix(limit - 1)) + "…" : safe
        }

        static func target(_ step: ReceiptSteps.Step) -> String {
            for key in ["path", "file", "query", "subject", "url", "name", "item", "handle", "id"] {
                guard let value = step.args[key]?.nonblankString else { continue }
                let target = key == "path" || key == "file" ? (value as NSString).lastPathComponent : value
                return step.call + " " + target
            }
            return step.named
        }

        static func headline(_ result: JSONValue) -> String? {
            switch result {
            case .null: return nil
            case .array(let rows):
                guard let first = rows.first else { return "empty" }
                return headline(first) ?? "\(rows.count) items"
            case .object(let fields):
                for key in ["headline", "summary", "title", "answer", "detail", "message", "text", "stdout", "preview"] {
                    if let words = fields[key]?.nonblankString { return words }
                }
                for key in ["result", "results", "matches", "items", "entries", "rows", "hits", "data", "content", "value", "receipt"] {
                    guard let value = fields[key], let fact = headline(value) else { continue }
                    return fact
                }
                if let count = fields["count"]?.exactIntegerValue, count >= 0 { return "count \(count)" }
                if fields["text"] == .string("") || fields["stdout"] == .string("") { return "empty text" }
                if let status = fields["http_status"]?.exactIntegerValue { return "HTTP \(status)" }
                return fields["returned"]?.nonblankString
            case .string(let words): return words.isEmpty ? "empty" : words
            default: return result.scalarText
            }
        }
    }
}
