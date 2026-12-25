import Synchronization
import Foundation

// Blueprint: | `ToolActivityPresentation.swift` | `ToolActivityPresentation`: bounded display copy; execution stays unchanged |

public enum ToolActivityPresentation {
    public static func title(_ name: String) -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let title = titles[name.lowercased()] { return title }
        if name.lowercased().hasPrefix("fetch.") {
            let source = name.dropFirst("fetch.".count)
                .split(whereSeparator: { $0 == "_" || $0 == "." || $0 == "-" }).joined(separator: " ")
            if source.lowercased() == "keyless" { return "Fetch from the web" }
            if let first = source.first { return "Fetch from " + first.uppercased() + source.dropFirst() }
        }
        let words = name.split(whereSeparator: { $0 == "_" || $0 == "." || $0 == "-" })
            .joined(separator: " ")
        guard let first = words.first else { return "Use a tool" }
        return first.uppercased() + words.dropFirst()
    }

    public static func knownTitle(_ name: String) -> String? {
        titles[name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()]
    }

    public static func progress(_ name: String, args: [String: String] = [:]) -> String {
        switch name.lowercased() {
        case "app":
            if let page = plainName(args["page"]) { return "Opening \(page)" }
            if let item = args["item"] {
                let head = item.split(separator: ".").first.map(String.init)
                return plainName(head).map { "Opening \($0)" } ?? "Opening it"
            }
            if args["find"] != nil { return "Looking it up" }
            if args["script"] != nil { return "Running a few steps" }
            return "Looking around"
        case "act": return plainName(args["app"]).map { "Working in \($0)" } ?? "Working on your Mac"
        case "screen": return plainName(args["app"]).map { "Looking at \($0)" } ?? "Looking at your screen"
        case "point": return "Pointing something out"
        case "go": return opening(args["name"])
        case "wait": return plainName(args["agent"]).map { "Waiting on \($0)" } ?? "Waiting for the screen"
        case "agent_message": return plainName(args["agent"]).map { "Messaging \($0)" } ?? "Messaging an agent"
        case "agent_read": return plainName(args["agent"]).map { "Reading \($0)'s reply" } ?? "Reading a reply"
        case "time_now": return "Checking the time"
        case "git_log": return "Checking recent commits"
        case "git_status": return "Checking repo status"
        case "git_diff": return "Checking repo diff"
        case "repo_dirty_summary": return "Checking repo state"
        case "read_file", "file_excerpt": return "Reading file"
        case "list_dir": return "Listing folder"
        case "recall_memory", "recall_search": return "Searching memory"
        case "search_kg": return "Looking for connections in memory"
        default:
            let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let words = titles[key] ?? actionLabels.withLock { $0[key] }
            return words.flatMap(underway) ?? title(name)
        }
    }

    public static func installActionLabels(_ labels: [String: String]) {
        actionLabels.withLock { $0 = labels }
    }

    private static let actionLabels = Mutex([String: String]())

    public static func act(_ action: String) -> String {
        actionLabels.withLock { $0[action] }.map(acting).flatMap { $0.isEmpty ? nil : $0 } ?? title(action)
    }

    public static func acting(_ label: String) -> String {
        (label.components(separatedBy: ". ").first ?? label).prefix { !"(;:,".contains($0) }
            .trimmingCharacters(in: CharacterSet(charactersIn: ".").union(.whitespacesAndNewlines))
    }

    private static func underway(_ label: String) -> String? {
        let words = acting(label)
        guard let first = words.split(separator: " ").first else { return nil }
        let verb = first.lowercased()
        guard underwayVerbs.contains(verb) else { return words }
        let ing = doubledVerbs.contains(verb) ? verb + String(verb.suffix(1)) + "ing"
            : verb.hasSuffix("e") && !verb.hasSuffix("ee") ? String(verb.dropLast()) + "ing"
            : verb + "ing"
        return ing.prefix(1).uppercased() + ing.dropFirst() + words.dropFirst(first.count)
    }

    private static let underwayVerbs: Set<String> = Set("""
        archive acknowledge dismiss mark repair act clean open withdraw approve deny show rename pin unpin
        stop regenerate steer send remove compact export close read go add make switch check set test refresh
        sign disconnect turn warm restart revoke back restore delete pause resume release consolidate rewrite
        run decline think reflect settle reset leave include clear enable disable roll quarantine write queue
        drop try save search list create update post find look ask message connect complete commit forget
        review rebuild append amend start cancel generate edit install break talk fetch get query hold
        keep pick give accept merge throw bring say choose change see schedule count do take click inspect recall
        tidy undo calm share enter replace allow pair use paste build put let report finish press cross attach
        learn tell copy reply move wait decide correct
        """.split(whereSeparator: \.isWhitespace).map(String.init))
    private static let doubledVerbs: Set<String> = ["pin", "unpin", "stop", "set", "reset", "run", "drop", "commit", "forget", "get", "put", "let"]

    private static func opening(_ destination: String?) -> String {
        let raw = destination?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lower = raw.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://"), let host = URL(string: raw)?.host() {
            return "Opening " + (host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)
        }
        if lower.hasPrefix("x-apple.systempreferences:") { return "Opening System Settings" }
        if raw.contains("/") || raw.hasPrefix("~") { return "Opening a file" }
        return plainName(raw).map { "Opening \($0)" } ?? "Opening it"
    }

    private static func plainName(_ raw: String?) -> String? {
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty, text.count <= 32,
              text.allSatisfy({ $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" || $0 == "'" })
        else { return nil }
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    public static func title(steps: [String]) -> String? {
        var seen: Set<String> = []
        let named = steps.map { act($0) }.filter { seen.insert($0).inserted }
        guard let first = named.first else { return nil }
        return named.count == 1 ? first : first + " and \(named.count - 1) more"
    }

    public static func finished(_ name: String, outcome: String? = nil, detail: String? = nil, steps: [String] = [], title step: String? = nil) -> String {
        let app = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "app"
        let what = step ?? (app ? title(steps: steps) ?? title(name) : knownTitle(name) ?? act(name))
        if let outcome {
            let label: String
            switch outcome {
            case "succeeded": label = "Completed"
            case "failed": label = "Failed"
            case "refused": label = "Refused"
            case "cancelled": label = "Stopped"
            case "timeout": label = "Timed out"
            case "waiting": label = "Waiting on you"
            case "under_way": label = "Under way"
            default: label = "Completion not confirmed"
            }
            return "\(label): \(what)" + (detail.flatMap { $0.isEmpty ? nil : " · \($0)" } ?? "")
        }
        return "Finished: \(what)"
    }

    public static func approvalText(_ text: String, tool: String) -> String {
        guard !tool.isEmpty else { return text }
        let phrase = title(tool)
        let words = tool.split(whereSeparator: { $0 == "_" || $0 == "." }).joined(separator: " ")
        if text == "Allow me to use \(words)?" {
            return "Allow me to \(phrase.prefix(1).lowercased())\(phrase.dropFirst())?"
        }
        return text
    }

    private static let titles = [
        "read": "Read a document", "apply_patch": "Edit files", "read_file": "Read a file",
        "go": "Open an app, file or page", "act": "Use an app on screen", "screen": "Look at the screen", "point": "Point at something on screen",
        "menu": "Read an app's menus", "menu_press": "Choose a menu item", "wait": "Wait for the screen",
        "clipboard_read": "Read the clipboard", "clipboard_write": "Copy to the clipboard",
        "chat_reply": "Reply to a conversation",
        "restart_app": "Restart the app",
        "write_file": "Write a file", "git": "Work with version history", "install_app": "Install the app",
        "shell": "Run a command", "list_dir": "List files", "image_generate": "Create an image",
        "bash": "Run a command",
        "studio_journal": "Write a working note",
        "desk_breakdown": "Break down a task",
        "mac_calendar_delete_event": "Delete a calendar event",
        "mac_calendar_create_event": "Create a calendar event",
        "mac_calendar_modify_event": "Update a calendar event",
        "mac_calendar_list_upcoming": "Read upcoming calendar events",
    ]

}
