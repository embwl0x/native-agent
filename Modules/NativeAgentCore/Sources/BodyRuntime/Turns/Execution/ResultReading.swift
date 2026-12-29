import DeskCore
import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ResultReading.swift` | Pair the fitted result with its call. Each successful source reader identifies paths on the receipt, including the step of a batch, independently of the projection. |

struct ResultReading: Sendable {
    typealias Path = [JSONValue]
    let call: ToolDispatchRecord
    let shown: JSONValue

    static func offered(_ records: ArraySlice<ToolDispatchRecord>, in messages: [LLMMessage]) -> [Self] {
        guard !records.isEmpty else { return [] }
        var remaining = [String: [ToolDispatchRecord]]()
        for record in records {
            if let id = record.id { remaining[id, default: []].append(record) }
        }
        var found = [Self]()
        for message in messages.reversed() where message.role == .user {
            for case .toolResult(let id, let text, _) in message.content.reversed() {
                guard let record = remaining[id]?.popLast() else { continue }
                if remaining[id]?.isEmpty == true { remaining[id] = nil }
                if !ChatToolDispatchTracer.isPreview(tool: record.name, input: record.input) {
                    let shown = (try? JSONValue.parse(Data(text.utf8))) ?? .string(text)
                    found.append(Self(call: record, shown: shown))
                }
                if remaining.isEmpty { return found.reversed() }
            }
        }
        return found.reversed()
    }

    static func retainWholeLooks(_ records: inout [ToolDispatchRecord], in messages: [LLMMessage]) {
        guard records.contains(where: { $0.wholeLook != nil }) else { return }
        var shown = [String: String]()
        for message in messages where message.role == .user {
            for case .toolResult(let id, let content, false) in message.content { shown[id] = content }
        }
        for index in records.indices {
            guard let text = records[index].wholeLook else { continue }
            let held = records[index].id.flatMap { shown[$0] }
            records[index].lookHeld = held?.utf8.elementsEqual(text.utf8) == true
            if !records[index].lookHeld { records[index].wholeLook = nil }
        }
    }

    static func pointerOnly(_ text: String) -> Bool {
        guard text.contains("bounded_tool_result"), let fields = (try? JSONValue.parse(Data(text.utf8)))?.objectValue,
              fields["provider_projection"] == .string("bounded_tool_result") else { return false }
        return !pageFields.contains { fields[$0] != nil }
    }

    static let pageFields = ["sections", "matches", "text_previews", "selected", "content", "text", "steps"]

    struct Field: Sendable {
        let value: JSONValue
        let path: Path

        subscript(_ key: String) -> Field {
            Field(value: value.objectValue?[key] ?? .null, path: path + [.string(key)])
        }

        var rows: [Field] {
            (value.arrayValue ?? []).enumerated().map { Field(value: $1, path: path + [.int(Int64($0))]) }
        }

        func words(_ names: String...) -> [Path] {
            names.compactMap { name in self[name].value.stringValue == nil ? nil : self[name].path }
        }

        var body: Field {
            let fields = value.objectValue
            return fields?["action"] != nil && fields?["result"] != nil ? self["result"] : self
        }
    }

    struct Sources: Sendable {
        var words: [Path] = []
        var pages: [Path] = []
    }

    static func sources(_ receipt: JSONValue, name: String, input: [String: JSONValue], turn: Turn) -> Sources {
        let tool = ToolNameAliases.canonical(name)
        var result = Sources()
        guard turn.doorPreview == nil, !ChatToolDispatchTracer.isPreview(tool: tool, input: input),
              (input["script"] ?? .null) == .null else { return result }
        func step(_ row: Field, _ sent: [String: JSONValue]) {
            let reply = ToolResult(row.value)
            guard reply.outcome == .succeeded, reply.hasReadEvidence(), sent["preview"] != .bool(true),
                  row["execution"].value != .string("preview"), (sent["actions"] ?? .null) == .null,
                  (sent["script"] ?? .null) == .null, row["redacted"].value != .bool(true),
                  row.body["redacted"].value != .bool(true) else { return }
            let body = row.body
            if tool == "app", (sent["action"] ?? .null) == .null {
                guard sent["item"]?.nonblankString != nil, body["page_read"].value == .bool(true),
                      body["page"].value == .string("chat") else { return }
                result.words += body["conversation"].conversation()
                return
            }
            guard let binding = try? AppActionBinding.action(tool: tool, input: sent, turn: turn), binding.read else { return }
            var pages = binding.tool == "tool_result_page"
            if binding.tool == "context_expand",
               case .delegated(let target)? = try? ContextExpandRoute.translate(input: sent["args"]?.objectValue ?? sent) {
                pages = target.tool == "tool_result_page"
            }
            if pages { result.pages.append(body.path) }
            else { result.words += body.sources(for: binding.tool) }
        }
        let root = Field(value: receipt, path: [])
        if tool == "app", let calls = input["actions"]?.arrayValue {
            for row in root.body["receipts"].rows {
                if let sent = ReceiptSteps.request(row["step"].value, in: calls) { step(row, sent) }
            }
        } else { step(root, input) }
        return result
    }
}

private extension ResultReading.Field {

    func sources(for tool: String) -> [ResultReading.Path] {
        switch tool {
        case "read_chat_message": return history()
        case "search_chat_history":
            return (self["hits"].rows + self["conversations"].rows).flatMap { hit -> [ResultReading.Path] in
                guard hit["session_id"].value != .string(Attention.stream) else { return [] }
                let own = hit["own_messages"].rows.filter { $0.value.objectValue?["agent"] == nil }
                return own.flatMap { $0.words("preview") } + hit.history() + hit["surrounding_messages"].rows.flatMap { $0.history() }
            }
        case "chat_conversations": return conversation()
        case "agent_read":
            return self["exchanges"].rows.flatMap { row -> [ResultReading.Path] in
                let values = row.value.objectValue ?? [:]
                let heard = [nil, .string("you"), .string("the user")].contains(values["asked_by"]) ? "answer" : "asked"
                return values[heard + "_clipped"] == nil ? row.words(heard) : []
            }
        case "web_search":
            let snippets = self["results"].rows.flatMap { $0.words("title", "snippet") }
            let boxes = self["infoboxes"].rows.flatMap { $0.words("title", "summary") }
            return words("text") + self["answers"].rows.filter { $0.value.stringValue != nil }.map(\.path) + snippets + boxes
        case "read_page", "browser.read_text": return words("title", "text", "content", "markdown")
        case "read_file", "file_excerpt":
            if value.stringValue != nil { return [path] }
            return ([self] + self["files"].rows.map { $0["result"] }).flatMap { file -> [ResultReading.Path] in
                guard file["redacted"].value != .bool(true) else { return [] }
                for key in ["content", "excerpt"] where file[key].value.stringValue != nil { return [file[key].path] }
                return file["nearest"].rows.flatMap { $0.words("text") } + file["records"].rows.flatMap { $0.words("text") }
            }
        case "mac_calendar_list_upcoming": return self["events"].rows.flatMap { $0.words("title") }
        case "mac_reminders_query", "mac_reminders_read", "mac_reminders_list_due_today":
            let parts = ["today", "overdue"].flatMap { self[$0]["reminders"].rows }
            return (self["reminders"].rows + parts + [self]).flatMap { $0.words("title", "notes") }
        default: return []
        }
    }

    func history() -> [ResultReading.Path] {
        guard let row = value.objectValue else { return [] }
        let origin = row["origin"]?.objectValue
        guard row["role"] == .string("user"), row["session_id"] != .string(Attention.stream), row["agent"] == nil,
              origin?["authored"] != .string("agent"), origin?["agent"] != .string("self") else { return [] }
        if let author = MessageAttribution.recorded(in: row) {
            switch author.speaker {
            case .owner, .person: break
            default: return []
            }
        } else if row["author"] != .string(ChatHistorySearchRow.ownerAuthor) { return [] }
        return words("text", "preview", "excerpt")
    }

    func conversation() -> [ResultReading.Path] {
        guard let session = self["session_id"].value.nonblankString, session != Attention.stream else { return [] }
        return self["messages"].rows.flatMap { message -> [ResultReading.Path] in
            guard let row = message.value.objectValue, row["role"] == .string("user"),
                  let stamp = TranscriptRowStamp(json: row["stamp"]), stamp.source == nil,
                  !stamp.contact, stamp.steeredBy.isEmpty else { return [] }
            return message.words("text")
        }
    }
}
