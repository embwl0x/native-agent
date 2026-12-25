import Foundation
import PersistenceCore
import SenseCore
// Blueprint: | `SessionWords.swift` | The one judge, for both session readers, of which words in a saved message are the user's and what the rest of it is; and `Told`, a source text redacted whole, the only text a story may cut |

struct Told: Sendable, Equatable {
    let text: String

    init(_ source: String) { text = TurnTraceRedactor.redactText(source) }
}

struct SessionWords: Sendable, Equatable {
    private(set) var told = Told("")
    var with: [String] = []
    var notices: [String] = []
    var command = false
    private var reminded = false

    static let schedule = "a scheduled task"
    static let task = "a task notice"
    static let peer = "another agent's message"
    static let compaction = "a compaction summary"
    static let reminder = "a reminder"

    var text: String { told.text }
    var isEmpty: Bool { text.isEmpty && with.isEmpty }
    var notice: String? { notices.first ?? (reminded ? Self.reminder : nil) }
    var line: Told { text.isEmpty ? Told(with.joined(separator: ", ")) : told }

    private enum Part {
        case dropped
        case reminder
        case with(String)
        case notice(String)
        case shell
        case command
        case arguments
        case reply
    }

    private static let parts: [String: Part] = [
        "system-reminder": .reminder, "local-command-caveat": .dropped, "local-command-stdout": .dropped, "local-command-stderr": .dropped,
        "bash-stdout": .dropped, "bash-stderr": .dropped, "command-message": .dropped, "recent-project-folders": .dropped,
        "side-sessions-event": .dropped, "tools-used-before-summary": .dropped, "artifact-content-authored-by-others": .dropped,
        "environment_context": .dropped, "user_instructions": .dropped, "recommended_plugins": .dropped,
        "artifact-view-context": .with("an open page"), "pasted_content": .with("pasted text"),
        "task-notification": .notice(task), "cross-session-message": .notice(peer), "scheduled-task": .notice(schedule),
        "bash-input": .shell, "command-name": .command, "command-args": .arguments, "send_user_message_question_reply": .reply,
    ]

    private static func part(_ tag: Substring) -> Part? {
        parts[String(tag)] ?? (tag.hasPrefix("external_codex_apps_") ? .with("an open page") : nil)
    }

    init() {}

    init(said words: String) { told = Told(words) }

    init(_ raw: String) {
        var rest = Self.request(raw, with: &with)
        var words = "", name = "", arguments = "", shell = ""
        while let open = rest.firstIndex(of: "<") {
            let tag = rest[rest.index(after: open)...].prefix { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
            let attributes = rest[tag.endIndex...]
            guard let part = Self.part(tag), attributes.first == ">" || attributes.first == " ",
                  let bracket = attributes.firstIndex(of: ">") else {
                words += rest[...open]
                rest = rest[rest.index(after: open)...]
                continue
            }
            let inside = rest[rest.index(after: bracket)...]
            guard let close = inside.range(of: "</\(tag)>") else {
                words += rest[...open]
                rest = rest[rest.index(after: open)...]
                continue
            }
            words += rest[..<open]
            let body = inside[..<close.lowerBound]
            rest = inside[close.upperBound...]
            switch part {
            case .dropped: break
            case .reminder: reminded = true
            case .with(let label): if !with.contains(label) { with.append(label) }
            case .notice(let label): if !notices.contains(label) { notices.append(label) }
            case .shell: shell = body.trimmingCharacters(in: .whitespacesAndNewlines)
            case .command: name = body.trimmingCharacters(in: .whitespacesAndNewlines)
            case .arguments: arguments = body.trimmingCharacters(in: .whitespacesAndNewlines)
            case .reply:
                let answers = JSONValue.objectArray(try? JSONValue.parse(Data(body.utf8))).compactMap { $0["answer"]?.nonblankString }
                if answers.isEmpty { with.append("an answer to its question") } else { words += answers.joined(separator: "\n") }
            }
        }
        words += rest
        let own = words.trimmingCharacters(in: .whitespacesAndNewlines)
        command = own.isEmpty && !(name.isEmpty && shell.isEmpty)
        told = Told([name, arguments, shell.isEmpty ? "" : "! " + shell, own].filter { !$0.isEmpty }.joined(separator: " "))
    }

    init(content: JSONValue?) {
        if let text = content?.stringValue {
            self.init(text)
            return
        }
        let blocks = JSONValue.objectArray(content)
        self.init(blocks.compactMap { $0["type"] == .string("text") ? $0["text"]?.stringValue : nil }.joined(separator: "\n"))
        let kinds = blocks.compactMap { $0["type"]?.stringValue }
        let images = kinds.filter { $0 == "image" || $0 == "localImage" }.count
        if images > 0 { with.append(images == 1 ? "an image" : "\(images) images") }
        if kinds.contains("document") { with.append("an attached file") }
    }

    private static func request(_ raw: String, with: inout [String]) -> Substring {
        let whole = raw.drop(while: \.isWhitespace)
        guard whole.hasPrefix("# "), let mark = whole.range(of: "## My request for Codex:") else { return whole }
        with.append(whole[..<mark.lowerBound].contains("# Files mentioned by the user") ? "attached files" : "app context")
        return whole[mark.upperBound...]
    }
}
