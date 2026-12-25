import Foundation
import NativeAgentShared
import MacNerves
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
// Blueprint: | `AgentScreen+TextRooms.swift` | Render generic room text and bind stable action names for the visible page |

extension AgentScreen {
    static let textPageSize = 8

    static func textRoomName(_ location: AgentWorkspaceLocation) -> String? {
        switch location {
        case .arrivals: return "arrivals"
        case .conversations: return "conversations"
        case .area(let id): return id == "notify" ? id : placeNames.first { $0.value == id }?.key ?? id
        case .page(let inner, _): return textRoomName(inner)
        case .record(let tool, _, _): return commsFamily[tool] ?? coreRooms[tool]
        default: return nil
        }
    }

    static func key(_ place: AgentWorkspaceLocation) -> String? {
        guard case .record(let tool, let input, _) = place else { return nil }
        let stable: [String: JSONValue]
        if tool == "contacts_search", let id = input["identifier"]?.stringValue, !id.isEmpty {
            stable = ["identifier": .string(id)]
        } else {
            stable = input.filter { $0.key != "position" }
        }
        return try? JSONValue.object(["tool": .string(tool), "input": .object(stable)]).serialize(pretty: false)
    }

    static func recordIdentity(_ key: String) -> String? {
        guard case .object(let row)? = try? JSONValue.parse(Data(key.utf8)),
              let tool = row["tool"]?.stringValue, let input = row["input"]?.objectValue else { return nil }
        return self.key(.record(tool: tool, input: input, title: ""))
    }

    static func itemPlace(workspace: WorkspaceOperation, _ room: String, _ n: Int, dataRoot: URL) throws -> AgentWorkspaceLocation? {
        let retained = try withNames(workspace: workspace, dataRoot) { book in
            (book.id("item." + room, n), book.titles?["item." + room + ":" + String(n)])
        }
        guard let id = retained.0,
              case .object(let row)? = try? JSONValue.parse(Data(id.utf8)),
              case .string(let tool)? = row["tool"], case .object(let input)? = row["input"] else { return nil }
        guard let title = retained.1 ?? row["title"]?.stringValue else {
            throw NameFailure("The retained item has no display metadata: \(room).\(n)")
        }
        if tool == "recent_trace_summary" {
            return .record(tool: "trace_receipts", input: input.filter { $0.key != "view" && $0.value != .null }, title: title)
        }
        return .record(tool: tool, input: input, title: title)
    }

    static func textRoom(workspace: WorkspaceOperation, _ room: String, place: AgentWorkspaceLocation, projection: WorkspacePage,
                         status: JSONValue, dataRoot: URL, scope: String = "", now: Date = Date()) -> String {
        do {
            let projection = AgentWorkspaceReadiness.filter(workspace: workspace, projection)
            func text(_ value: JSONValue?) -> String? {
                switch value {
                case .string(let text)?: return text.trimmedNonEmpty
                case .int(let n)?: return String(n)
                case .double(let n)?: return String(n)
                case .bool(let b)?: return b ? "yes" : nil
                default: return nil
                }
            }
            let fields: [(key: String, lead: String)] = [("sender", ""), ("from", ""), ("who", ""), ("with", ""), ("kind", ""), ("site", ""),
                ("start_at", ""), ("start", ""), ("date", ""), ("when", ""), ("due_at", "due "), ("due", "due "), ("updated", ""),
                ("state", ""), ("summary", ""), ("snippet", ""), ("preview", ""), ("path", ""), ("url", ""), ("source", "")]
            func summary(_ content: JSONValue, title: String) -> String {
                if case .string(let text) = content { return firstLine(text) }
                guard case .object(let row) = content else { return "" }
                var parts = fields.compactMap { field -> String? in
                    guard var value = text(row[field.key]).map(firstLine), !value.isEmpty, value != title else { return nil }
                    let bare = title.hasSuffix("…") ? String(title.dropLast()) : title
                    if !bare.isEmpty, value.hasPrefix(bare) || (value.count >= 20 && bare.hasPrefix(value)) { return nil }
                    if let at = NativeTimestampFormat.parseISO8601FractionalFirst(value) { value = friendly(at, now: now) }
                    else if field.key == "sender", let angle = value.firstIndex(of: "<"), angle > value.startIndex {
                        value = value[..<angle].trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                    }
                    return field.lead + value
                }.prefix(3).map { clip($0, room == "research" ? 110 : 40) }
                if row["unread"] == .bool(true) { parts.append("unread") }
                return parts.joined(separator: " · ")
            }
            let status = text(status) ?? "ok"
            let reply = ToolResult(projection.content)
            let fine = reply.hasReadEvidence()
            let content = JSONValue.objectOrEmpty(projection.content)

            var items: [(item: AgentWorkspaceItem, times: Int, key: String?)] = []
            for item in projection.items.dropFirst(projection.page * textPageSize).prefix(textPageSize) {
                let row = JSONValue.objectOrEmpty(item.content)
                let showCompletedReminder = room == "reminders" && (content["include_completed"] == .bool(true) || projection.items.count == 1)
                if row["completed"] == .bool(true) && !showCompletedReminder { continue }
                let key = item.actions.first.map { identity($0.action, label: $0.label) }
                if let last = items.last, let first = item.actions.first, let prior = last.item.actions.first,
                   case .open(.record) = first.action, case .open(.record) = prior.action,
                   key == last.key {
                    items[items.count - 1].times += 1
                }
                else { items.append((item, 1, key)) }
            }
            let roomVerbs = projection.actions.map(\.label)
            var names: [String: AgentWorkspaceAction] = [:], pages: [String: String] = [:]
            var rowVerb: (String, String)?
            let trouble = try room != "connections" ? [:] : sendTrouble(workspace: workspace, agents: items.compactMap { entry -> String? in
                guard case .open(.record("agent_read", let input, _))? = entry.item.actions.first?.action, case .string(let agent)? = input["agent"] else {
                    return nil }
                return agent
            }, dataRoot: dataRoot, now: now)
            let lines: [(String, String)] = try withNames(workspace: workspace, dataRoot) { book in
                var numbers = try book.itemNumbers(items.compactMap { entry in
                    entry.key.map { ("item." + room, $0, entry.item.title) }
                }).makeIterator()
                return try items.map { entry in
                    let item = entry.item
                    var name = "·"
                    let opens = item.actions.first.map { opening($0.action) } ?? true
                    if let first = item.actions.first, let number = numbers.next() {
                        name = room + ".\(number)"
                        if opens { names[name] = first.action }
                    }
                    var more = "", own: [(String, String)] = []
                    var taken: Set<String> = []
                    for (index, button) in item.actions.enumerated() where index == 0 ? !opens : !roomVerbs.contains(button.label) {
                        if case .open(.record("app", let input, _)) = button.action, let tool = input["find"]?.stringValue {
                            let action = workspace.ports.tools.appAction(tool) ?? tool
                            let args = try (input["args"] ?? .object([:])).serialize(pretty: false)
                            own.append(("app {action:\"\(action)\", args:\(args)}", button.label))
                            more += " · app " + action
                            continue
                        }
                        let verb = name + "." + word(button.label, room: room, taken: &taken)
                        names[verb] = button.action
                        more += " · " + verb + (button.needsText ? " (text)" : "")
                        own.append((verb, clip(button.label, 56) + (button.needsText ? " (text)" : "")))
                        if index == 0, rowVerb == nil { rowVerb = (room + ".N." + String(verb.split(separator: ".").last ?? ""), clip(button.label, 56)) }
                    }
                    var about = summary(item.content, title: item.title)
                    if case .open(.record("agent_read", let input, _))? = item.actions.first?.action, case .string(let agent)? = input["agent"],
                       let warning = trouble[agent.lowercased()] { about = about.isEmpty ? warning : about + " · " + warning }
                    if !opens {
                        pages[name] = screen([name, clip(item.title, 60)], [about.isEmpty ? [] : [clip(about, 110)]], verbs: own, back: "Back: \(room).")
                    }
                    if room == "notes", JSONValue.objectOrEmpty(item.content)["status"] == .string("unavailable") {
                        return (name, clip(item.title, 60) + "\n"
                            + wrap(failureFace(item.content), width: 100).map { "      " + $0 }.joined(separator: "\n"))
                    }
                    if room == "status", !item.title.hasSuffix(" · ok"), case .string(let detail)? = JSONValue.objectOrEmpty(item.content)["summary"], !detail.isEmpty {
                        return (name, clip(item.title, 60) + more + "\n" + wrap(detail, width: 100).map { "      " + $0 }.joined(separator: "\n"))
                    }
                    return (name, clip(item.title, 60) + (entry.times > 1 ? " ×\(entry.times)" : "") + (about.isEmpty ? "" : " · " + about) + more)
                }
            }
            if !workspace.previewing {
                itemPages.keep(dataRoot, pages, room: room)
            }
            var taken: Set<String> = [], verbs: [(String, String)] = []
            if items.contains(where: { !$0.item.actions.isEmpty }) { verbs.append((room + ".N", "open one")) }
            if let rowVerb { verbs.append(rowVerb) }
            if room != "mail" || (!items.isEmpty && items.allSatisfy({
                guard (JSONValue.objectOrEmpty($0.item.content)["scope"] ?? content["scope"] ?? .string("inbox")) == .string("inbox") else { return false }
                if case .string(let expectedID)? = JSONValue.objectOrEmpty($0.item.content)["expected_message_id"] { return !expectedID.isEmpty } else { return false }
            })) { verbs += (commsItemVerbs[room] ?? []).filter { AgentWorkspaceReadiness.allows(workspace: workspace, tool: $0.tool) }.map { ($0.name,
                $0.about) } }
            if room == "mail", !items.isEmpty {
                if AgentWorkspaceReadiness.allows(workspace: workspace, tool: "mail.read") {
                    verbs.append(("mail.read-batch", "read 1–10 messages (append mail.N names)"))
                }
                if content["scope"] != .string("sent"), AgentWorkspaceReadiness.allows(workspace: workspace, tool: "mail.triage") {
                    verbs += [("mail.mark-read-batch", "mark selected messages read (append mail.N names)"),
                              ("mail.flag-batch", "flag selected messages (append mail.N names)"),
                              ("mail.unflag-batch", "unflag selected messages (append mail.N names)"),
                              ("mail.archive-batch", "archive selected messages (append mail.N names)")]
                }
            }
            var buttons = projection.actions
            let source: AgentWorkspaceLocation = if case .page(let inner, _) = place { inner } else { place }
            if (projection.page + 1) * textPageSize < projection.items.count {
                buttons.removeAll { $0.label.hasPrefix("More") }
                buttons.append(.init(label: "More", action: .open(.page(source, projection.page + 1))))
            }
            if projection.page > 0 { buttons.append(.init(label: "Previous", action: .open(.page(source, projection.page - 1)))) }
            for button in buttons {
                if case .open(.record("app", let input, _)) = button.action, let tool = input["find"]?.stringValue {
                    let action = workspace.ports.tools.appAction(tool) ?? tool
                    let args = try (input["args"] ?? .object([:])).serialize(pretty: false)
                    verbs.append(("app {action:\"\(action)\", args:\(args)}", button.label))
                    continue
                }
                let name = room + "." + word(button.label, room: room, taken: &taken)
                names[name] = button.action
                verbs.append((name, clip(button.label, 56) + (button.needsText ? " (text)" : "")))
            }
            if !workspace.previewing { AgentNamed.shared.keep(dataRoot, names, room: room, scope: scope) }

            let width = min(22, (lines.map(\.0.count).max() ?? 0) + 2)
            let count = projection.items.count
            let unread = projection.items.filter { JSONValue.objectOrEmpty($0.content)["unread"] == .bool(true) }.count
            let continued = if case .record(_, let input, _) = source { (input["offset"] ?? .null) != .null } else { false }
            var header = [room.uppercased()] + roomCounts(content, fine: fine, status: status, listed: count, unreadRows: unread, page: projection.page,
                                                          continued: continued)
            if room == "activity", content["capture_enabled"] == .bool(false) { header = ["ACTIVITY", "capture off"] }
            if fine, content["status"] == .string("partial") { header.append("partial") }
            if lines.contains(where: { $0.0 != "·" }) { header.append(numbersNote) }
            var about = fine ? ["message", "detail", "about", "note", "error"].compactMap { text(content[$0]) }.prefix(2).flatMap {
                content["status"] == .string("partial") ? wrap($0, width: 100) : [clip($0, 110)]
            }
                : [failureFace(.object(content))]
            if notConnected(content) {
                header = [room.uppercased(), "not connected"]
                about = [failureFace(.object(content))]
            }
            return screen(header, [lines.isEmpty && about.isEmpty ? ["nothing here"] : lines.map { pad(clip($0.0, 24), width) + $0.1 },
                                   section(fine ? "ABOUT" : "READ", about),
                                   section("GAPS", pageGaps(projection.content))], verbs: verbs)
        } catch { return nameFailure(error) }
    }

    static func pageGaps(_ content: JSONValue) -> [String] {
        ["gaps", "unresponsive_engines"].flatMap { key -> [String] in
            guard case .array(let gaps)? = content.objectValue?[key] else { return [] }
            return gaps.compactMap(\.stringValue).flatMap { wrap($0) }
        }
    }

    static func identity(_ action: AgentWorkspaceAction, label: String) -> String {
        func input(_ value: [String: JSONValue]) -> String { (try? JSONValue.object(value).serialize(pretty: false)) ?? "" }
        switch action {
        case .open(let place): return key(place) ?? "open:" + (AgentWorkspaceNavigation.placeIdentity(place) ?? place.title)
        case .openArrival(let id): return "arrival:" + id
        case .perform(let tool, let bound, _, _, _): return "perform:" + tool + input(bound)
        case .message(let agent, let conversation, _): return "message:" + agent + "|" + (conversation ?? "")
        case .followUpSavedReply(let reply): return "followup:" + reply.entryID
        default: return "label:" + label
        }
    }

    static func word(_ label: String, room: String, taken: inout Set<String>) -> String {
        let skip: Set<String> = ["a", "an", "the", "to", "in", "my", "of", "for", "this", "that", "one", "your", "and", "or",
                                 "named", "with", "from", "items", "all", room, String(room.dropLast())]
        let words = label.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
            .filter { $0.count > 1 && !skip.contains($0) }
        var name = words.first ?? "go"
        if taken.contains(name), words.count > 1 { name += "-" + words[1] }
        var candidate = name, n = 2
        while taken.contains(candidate) { candidate = name + "\(n)"; n += 1 }
        taken.insert(candidate)
        return candidate
    }
}
