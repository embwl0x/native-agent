import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
// Blueprint: | `MindMemoryJudgment+Counted.swift` | One question to the agent's own model: which of a few open things does what came in end or break, and in which of its words; an answer whose words do not stand there is no answer |

extension MindMemoryJudgment {
    struct Touch: Sendable {
        let index: Int
        let breaks: Bool
        let words: String
        let source: Int?
    }

    func touched(by content: String, from sender: String, at: Date, among open: [Counted], passages: [(index: Int, text: String)]) async throws -> [Touch] {
        let route = Self.judgmentRoute(admitted: try await judgmentAdmission())
        let numbered = passages.count > 1
        let evidence = passages.map { TurnSecretRedactor.redactText($0.text) }
        let shown = numbered ? evidence.enumerated().map { "[\($0.offset + 1)] " + $0.element }.joined(separator: "\n")
            : TurnSecretRedactor.redactText(content)
        let rows: [JSONValue] = open.enumerated().map { index, one in
            var row: [String: JSONValue] = ["id": .int(Int64(index + 1)), "words": .string(TurnSecretRedactor.redactText(one.words)),
                                            "would_end_it": .string(TurnSecretRedactor.redactText(one.ends))]
            switch one.owner {
            case .plan: row["is"] = .string("what the user counts on")
            case .step: row["is"] = .string("a piece of my work that waits for this news")
            case .question: row["is"] = .string("a question of my own")
            case .stance: row["is"] = .string("a stance of my own")
            }
            row["move"] = one.move.map(JSONValue.string)
            row["by"] = one.by.map { .string(Self.localTime($0)) }
            row["since"] = one.since.map { .string(Self.localTime($0)) }
            return .object(row)
        }
        let prompt = try completionPolicy("counted", arguments: [Self.localTime(at), TurnSecretRedactor.redactText(sender),
            EvidenceFrame.quoted(shown), JSONValue.array(rows).serialize(pretty: false)])
        let call = LLMCall(turn: nil, surface: route.surface, purpose: "counted")
        let text = try await judgedText(prompt: prompt,
            system: SystemPromptSegments(stable: completionPolicy("counted", section: "system"), dynamic: ""),
            purpose: "counted", policyScope: .counted, route: route, call: call)
        return try await Self.settledObject(text: text, route: route, call: call) { fields in
            guard case .array(let answers)? = fields["touched"] else {
                throw route.failed(.missingSections, recovery: "touched must be an array.")
            }
            var seen: Set<Int> = []
            return answers.compactMap { answer in
                guard let answer = answer.objectValue, case .int(let id)? = answer["id"], id > 0, id <= open.count,
                      let does = answer["does"]?.stringValue, ["ends", "breaks"].contains(does),
                      let quote = answer["words"]?.stringValue else { return nil }
                let source: Int?, passage: String
                if numbered {
                    guard case .int(let number)? = answer["source"], number > 0, number <= passages.count else { return nil }
                    source = passages[Int(number) - 1].index
                    passage = evidence[Int(number) - 1]
                } else {
                    source = passages.first?.index
                    passage = shown
                }
                guard let words = Self.standing(quote, in: passage), seen.insert(Int(id)).inserted else { return nil }
                return Touch(index: Int(id) - 1, breaks: does == "breaks", words: words, source: source)
            }
        }
    }

    static func localTime(_ at: Date) -> String {
        NativeTimestampFormat.localInstant(NativeTimestampFormat.plainZulu(at), in: .autoupdatingCurrent)
    }

    private static func standing(_ quote: String, in content: String) -> String? {
        func plain(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        let quote = plain(quote), content = plain(content)
        guard quote.count > 1, quote.contains(where: \.isLetter), let range = content.range(of: quote, options: .caseInsensitive) else { return nil }
        return String(content[range].prefix(280))
    }
}
