import DeskCore
import Foundation
import MacNerves
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ChatTranscriptEvidenceRendering+Call.swift` | One earlier call in history: the agent's own words for the step, what it asked and what came back in brief, the smallest facts whole, then the longest words, clipped with their full length named, and a count of what was left out |

extension ChatTranscriptEvidenceRendering {
    private static let askedLimit = 240
    private static let answerLimit = 600

    static func asked(_ name: String, input: JSONValue?) -> [String: JSONValue] {
        guard let input, case .object(let given) = input else { return [:] }
        var asked: [String: JSONValue] = [:]
        asked["step"] = ToolNameAliases.stepWords(name, input: input).map { JSONValue.string(ChatSecretRedactor.redactText($0)) }
        let sent = given["args"].flatMap { [JSONValue.null, .object([:])].contains($0) ? nil : receiptValue($0) }
        if let sent, !sent.isEmpty {
            asked["args"] = .string(SessionHistoryPromptRenderer.cap(ChatSecretRedactor.redactText(sent), askedLimit))
        }
        return asked
    }

    static func brief(_ result: JSONValue, besides kept: [String: JSONValue]) -> String? {
        let answer = ToolResult.stepAnswer(result)
        guard case .object(let fields) = answer else { return answer == .null ? nil : share([("", answer)]) }
        let plumbing = ToolResult.doorReceiptFields.union(ToolResult.wrappedReceiptFields + ["ability_run", "calls"])
            .union(fields["sandbox_mode"] == nil ? [] : ToolResult.processReceiptFields)
        return share(fields.compactMap { key, value in
            guard kept[key] == nil, !plumbing.contains(key),
                  ![JSONValue.null, .string(""), .array([]), .object([:])].contains(value) else { return nil }
            return (key, withoutUndoCue(value))
        })
    }

    private static func share(_ facts: [(key: String, value: JSONValue)]) -> String? {
        let lines = facts.map { fact in
            (name: fact.key.isEmpty ? "" : fact.key + ": ", text: ChatSecretRedactor.redactText(receiptValue(fact.value)), words: fact.value.stringValue != nil)
        }.sorted { ($0.text.count, $0.name) < ($1.text.count, $1.name) }
        var small = 0
        let whole = lines.prefix { small += $0.name.count + $0.text.count; return small <= answerLimit / 2 }
        let long = lines.dropFirst(whole.count).sorted { ($0.words ? 1 : 0, $0.text.count) > ($1.words ? 1 : 0, $1.text.count) }
        var left = answerLimit, said: [String] = []
        for line in whole + long {
            let room = left - line.name.count
            guard room > 0 else { break }
            said.append(line.name + (line.text.count <= room ? line.text : String(line.text.prefix(room)) + "…[of \(line.text.count) characters]"))
            left = room - line.text.count
        }
        if said.count < lines.count { said.append("and \(lines.count - said.count) more") }
        return said.isEmpty ? nil : said.joined(separator: ", ")
    }
}
