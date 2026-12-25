import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import MindCore
// Blueprint: | `CallWords.swift` | `CallWords`: one call's declaration of whose words its answer holds, and the addresses, links and commands of its own that stand in someone else's words read this turn and not in the user's |

struct CallWords: Sendable {
    private static let commandPieces = 40
    private let input: [String: JSONValue]
    private let turn: Turn
    private let whose: WhoseWords
    private let bundled: Bool
    private let acts: Bool

    init(tool: String, input: [String: JSONValue], turn: Turn) {
        let ran = ToolNameAliases.ranCall(tool, input: input)
        let binding = try? AppActionBinding.action(tool: ran.tool, input: ran.input, turn: turn)
        self.turn = turn
        bundled = binding?.bundled == true
        if ran.tool == "app" {
            self.input = ran.input["args"]?.objectValue ?? [:]
            whose = binding.map { $0.folded ? .own : $0.whose ?? .undeclared } ?? .own
            acts = binding?.read == false
        } else {
            self.input = ran.input
            let schema = AppActionBinding.declaredSchema(ran.tool)
            let inner = AuthoredToolEffects.isPrimitiveEffect(ran.tool)
            let ability = schema == nil && ChatToolDispatchTracer.abilityName(tool: ran.tool, input: ran.input) != nil
            whose = inner || ability ? .own : schema?.whose ?? .undeclared
            acts = !inner && !AuthoredToolEffects.shellReadOnly(ran.tool, input: ran.input)
                && (schema.map { $0.toolClass != .read || !$0.capabilities.contains(.safeRead) } ?? (binding?.read != true))
        }
    }

    func take(_ result: JSONValue, into words: WordsRead) -> [String]? {
        let fields = result.objectValue
        guard !["not_run", "preview"].contains(fields?["execution"]?.stringValue) else { return nil }
        if let label = whose.label(input: input, answer: result) {
            words.take([label], text: WhoseWords.text(in: result, besides: input))
            return nil
        }
        guard let named = WhoseWords.recorded(in: result) else { return nil }
        words.take(named, text: WhoseWords.text(in: result, besides: input))
        return bundled && (fields?["returned"]?.objectValue ?? fields)?[WhoseWords.key] != nil ? named : nil
    }

    func sights() async -> [String] {
        guard acts, let read = turn.wordsRead else { return [] }
        let found = Self.addressed(input, command: whose.command(in: input)).compactMap { said -> (said: String, label: String)? in
            guard let label = read.reading(where: { $0.contains(said) }) else { return nil }
            if let host = URL(string: said)?.host, label.hasSuffix(" " + host) { return nil }
            return (said, label)
        }
        guard !found.isEmpty else { return [] }
        var asked = turn.queryUserMessage ?? ""
        if turn.originPrincipal == "person" {
            asked += "\n" + (turn.userText ?? "") + "\n" + (await turn.personsAsk?()?.words ?? "")
        }
        return found.filter { !Self.asks(asked, for: $0.said) }
            .map { "\(WhoseWords.line($0.said)) stands in \($0.label) and not in what the user asked" }
    }

    private static func asks(_ asked: String, for said: String) -> Bool {
        let bare = said.replacing(/^[a-z]+:\/\/(?:www\.)?|\/$/, with: "")
        if asked.localizedCaseInsensitiveContains(bare) { return true }
        let digits = said.filter(\.isNumber)
        return !said.contains(where: \.isLetter) && asked.filter(\.isNumber).contains(digits.suffix(10))
    }

    private static func addressed(_ input: [String: JSONValue], command: String?) -> [String] {
        let address = /[A-Za-z][A-Za-z0-9+.-]*:\/\/\S+|www\.\S+|mailto:\S+|[^\s@<>"]+@[^\s@<>"]+\.[A-Za-z]{2,}|\+[0-9][0-9 ().-]{6,}[0-9]|\(?[0-9]{3}\)?[ .-]?[0-9]{3}[ .-]?[0-9]{4}|0x[0-9A-Fa-f]{40}|[A-Z]{2}[0-9]{2}[A-Z0-9 ]{11,30}/
        var found: [String] = []
        func walk(_ value: JSONValue) {
            switch value {
            case .string(let text):
                let said = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if said.wholeMatch(of: address) != nil { found.append(said) }
            case .array(let items): items.forEach(walk)
            case .object(let fields):
                for (name, value) in fields where !name.hasSuffix("id") && !name.hasPrefix("expected_") { walk(value) }
            default: break
            }
        }
        walk(.object(input))
        if let command {
            found += command.components(separatedBy: CharacterSet(charactersIn: ";&|\n")).map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { $0.count >= 8 }.prefix(commandPieces)
            found += command.split { $0.isWhitespace || "\"'`".contains($0) }.map(String.init).filter { $0.contains("://") }
        }
        return Set(found).sorted()
    }
}
