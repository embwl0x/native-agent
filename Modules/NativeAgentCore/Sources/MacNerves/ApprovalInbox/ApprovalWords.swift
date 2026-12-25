import Foundation
import NativeAgentShared
import PersistenceCore
import DeskCore

// Blueprint: | `ApprovalWords.swift` | `ApprovalWords.call`: a tool call in the user's words, the act, then what it is about as itself, who it goes to before what it says, then every other field. Only a field that holds an agent's identity reads as a name, the one resolved when the approval was filed, with the id beside it; one of the agent's own abilities reads as the name and purpose it had then; a press on a page reads as its terms: the site, what is pressed and the total |

public enum ApprovalWords {
    private static let identities: Set<String> = ["agent", "to", "peer", "peer_id", "provenance_by"]

    public static func agentIDs(in input: JSONValue?, under key: String = "") -> Set<String> {
        switch input {
        case .object(let fields)?: fields.reduce(into: []) { $0.formUnion(agentIDs(in: $1.value, under: $1.key)) }
        case .array(let items)?: items.reduce(into: []) { $0.formUnion(agentIDs(in: $1, under: key)) }
        case .string(let text)? where identities.contains(key) && (text.hasPrefix("peer:") || UUID(uuidString: text) != nil): [text]
        default: []
        }
    }

    public static func act(tool: String, input: JSONValue?, names: [String: JSONValue] = [:]) -> String {
        let fields = input?.objectValue ?? [:]
        if tool == "app", fields["action"] == nil, case .array(let entries)? = fields["actions"] {
            return bounded("These \(entries.count) together", actLimit)
        }
        if let press = PagePress(tool: tool, input: fields) { return bounded(press.title, actLimit) }
        let title: String
        if tool == "app", let action = fields["action"]?.stringValue {
            title = ToolActivityPresentation.act(action)
        } else {
            title = names[tool]?.stringValue ?? ToolActivityPresentation.title(tool)
        }
        return bounded(title, actLimit)
    }

    public static func call(tool: String, input: JSONValue?, names: [String: JSONValue] = [:]) -> (act: String, says: String) {
        let fields = input?.objectValue ?? [:]
        let named = Self.act(tool: tool, input: input, names: names)
        if tool == "app", fields["action"] == nil, case .array(let entries)? = fields["actions"] {
            let each = entries.map { call(tool: "app", input: $0, names: names).says }
            return (named, each.isEmpty ? named : named + ": " + each.joined(separator: "; "))
        }
        let args: [String: JSONValue]
        if tool == "app", fields["action"]?.stringValue != nil {
            args = fields["args"]?.objectValue ?? [:]
        } else {
            args = fields
        }
        if let press = PagePress(tool: tool, input: fields) {
            let filled = args["fields"].flatMap { plain($0, "fields", names) }
            return (named, bounded(press.says, valueLimit) + (filled.map { "; filled in " + $0 } ?? ""))
        }
        let shown = shownFields(args, names)
        let what = shown.enumerated().map { index, field in
            index == 0 && (shown.count == 1 || deciding.contains(field.key) && !labelled.contains(field.key)) ? field.value : words(for: field)
        }.joined(separator: "; ")
        return (named, what.isEmpty ? named : named + ": " + what)
    }

    private static let commands = ["command", "cmd", "script"]
    private static let messages = ["text", "message", "content", "body", "question", "prompt"]
    private static let deciding = ["path", "file_path", "paths", "directory"] + commands + ["url", "endpoint",
        "agent", "peer", "peer_id", "to", "recipient", "recipients", "chat_id", "channel"] + messages
        + ["title", "name", "subject", "setting", "value"]
    private static let labelled = ["chat_id", "channel", "value"]
    private static let plainKeys = ["provenance": "source", "provenance_by": "from"]

    private static func words(for field: (key: String, value: String)) -> String {
        (plainKeys[field.key] ?? field.key.replacingOccurrences(of: "_", with: " ")) + " " + field.value
    }

    private static func shownFields(_ fields: [String: JSONValue], _ names: [String: JSONValue]) -> [(key: String, value: String)] {
        fields.filter { !$0.key.hasPrefix("__") && !NativeAppSecretRedactor.isSecretArgName($0.key) }
            .sorted { (deciding.firstIndex(of: $0.key) ?? deciding.count, $0.key) < (deciding.firstIndex(of: $1.key) ?? deciding.count, $1.key) }
            .compactMap { key, value in plain(value, key, names).map { (key, bounded($0, valueLimit)) } }
    }

    private static func plain(_ value: JSONValue, _ key: String, _ names: [String: JSONValue]) -> String? {
        switch value {
        case .null: return nil
        case .bool(let on): return on ? "yes" : "no"
        case .int(let number): return String(number)
        case .double(let number): return String(number)
        case .string(let text):
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if commands.contains(key) || messages.contains(key) { return text.isEmpty ? nil : text }
            if identities.contains(key), let name = names[text]?.stringValue { return "\(name) (\(text))" }
            if text.utf8.count <= 35, let at = NativeTimestampFormat.parseISO8601FractionalFirst(text) { return at.formatted(date: .abbreviated, time: .shortened) }
            if text.hasPrefix("["), let list = try? JSONValue.parse(Data(text.utf8)), case .array = list { return plain(list, key, names) }
            return text.isEmpty ? nil : text
        case .array(let items):
            let words = items.compactMap { plain($0, key, names) }
            return words.isEmpty ? nil : words.joined(separator: " · ")
        case .object(let fields):
            let words = shownFields(fields, names).map(words(for:))
            return words.isEmpty ? nil : words.joined(separator: ", ")
        }
    }

    private static let actLimit = 80
    private static let valueLimit = 500

    private static func bounded(_ text: String, _ limit: Int) -> String {
        let flat = NativeAppSecretRedactor.redactText(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return flat.count > limit ? String(flat.prefix(limit)) + "…" : flat
    }
}
