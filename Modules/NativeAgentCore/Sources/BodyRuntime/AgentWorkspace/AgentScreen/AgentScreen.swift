import Foundation
import NativeAgentShared
import DeskCore
import MindCore
import PersistenceCore
// Blueprint: | `AgentScreen.swift` | Resolve workspace targets to pages and bound actions |

package enum AgentScreen {
    enum Target { case action(AgentWorkspaceAction), page(String) }

    package enum NameKind { case unknown, read, effect }
    package static func classify(workspace: WorkspaceOperation, _ name: String, dataRoot: URL, scope: String) async -> NameKind {
        switch await resolve(workspace: workspace, name, dataRoot: dataRoot, scope: scope, browserPages: []) {
        case nil: .unknown
        case .page, .action(.open), .action(.openArrival), .action(.moreWork): .read
        case .action(.perform(_, _, _, _, let isEffect)): isEffect ? .effect : .read
        default: .effect
        }
    }
    static let views: [String: AgentWorkspaceLocation] = [
        "home": .home, "people": .people(page: 0), "conversations": .conversations(page: 0),
        "arrivals": .arrivals
    ]
    static let reserved: Set<String> =
        Set(placeNames.keys).union(views.keys).union(AgentWorkspaceEnvironment.destinations.map(\.id)).union(["crews", "delegations", "elsewhere", "today"])

    static let verbs: Set<String> = ["say", "run", "note", "done", "drop", "status", "go", "click", "fill", "more"]

    static func browserBookmarkNumber(_ name: String) -> Int? {
        let prefix = "browser.tab"
        guard name.lowercased().hasPrefix(prefix) else { return nil }
        return Int(name.dropFirst(prefix.count))
    }

    static func resolve(workspace: WorkspaceOperation, _ raw: String, dataRoot: URL, scope: String, browserPages: [AgentWorkspaceLocation],
                        currentPlace: AgentWorkspaceLocation? = nil, locating: Bool = false) async -> Target? {
        let workspace = locating ? workspace.preview() : workspace
        do {
            var name = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if name.hasPrefix("agent/") {
                let id = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).dropFirst("agent/".count))
                guard id.hasPrefix("peer:") || id.hasPrefix("bot:") else { return nil }
                return .action(.open(.record(tool: "agent_read", input: ["agent": .string(id)], title: id)))
            }
            if name == "senses" {
                guard !locating else { return nil }
                return .page("MY SENSES\n" + (await sensesRows(workspace: workspace, dataRoot: dataRoot, now: Date(), full: true)).joined(separator: "\n"))
            }
            for (prefix, tool, field) in [("mac.look", "screen", "app"), ("mac.go", "go", "name")]
                where name == prefix || name.hasPrefix(prefix + " ") {
                let app = raw.trimmingCharacters(in: .whitespacesAndNewlines).dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
                let title = tool == "go" ? "Open an app" : app.isEmpty ? "Look at an app" : app
                return .action(.perform(tool: tool, input: app.isEmpty ? [:] : [field: .string(app)], title: title,
                                        textField: app.isEmpty ? field : nil, isEffect: tool == "go"))
            }
            if let target = buildTarget(workspace: workspace, name, dataRoot: dataRoot) { return target }
            if name.hasPrefix("elsewhere."), try !MemoryPolicyGate.crossSessionRecallEnabled(dataRoot: dataRoot) {
                guard !locating else { return nil }
                return .page(await elsewhereRoom(workspace: workspace, dataRoot: dataRoot, scope: scope))
            }
            let cachedName = name.hasPrefix("elsewhere.") ? scope + "\u{0}" + name : name
            if let page = itemPages.value(dataRoot, cachedName) { return .page(page) }
            if name == "elsewhere" {
                guard !locating else { return nil }
                return .page(await elsewhereRoom(workspace: workspace, dataRoot: dataRoot, scope: scope))
            }
            if name == "today" {
                guard !locating else { return nil }
                return .page(await todayRoom(workspace: workspace, dataRoot: dataRoot))
            }
            if name == "desk" { return .action(.open(.area("ongoing"))) }
            if let action = try namedAction(workspace: workspace, name, dataRoot: dataRoot, scope: scope) {
                if case .open(let place) = action, case .record = place { return open(place) }
                return .action(action)
            }
            if !locating, let target = await agentsTarget(workspace: workspace, name, dataRoot: dataRoot) { return target }
            if let comms = commsTarget(workspace: workspace, name, dataRoot: dataRoot) { return comms }
            var verb: String?
            if let dot = name.lastIndex(of: "."), verbs.contains(String(name[name.index(after: dot)...])) {
                verb = String(name[name.index(after: dot)...]); name = String(name[..<dot])
            }
            func open(_ place: AgentWorkspaceLocation) -> Target {
                return .action(.open(place))
            }
            if let web = webTarget(workspace: workspace, name, verb: verb, dataRoot: dataRoot, scope: scope) { return web }
            if name.hasPrefix("desk.") {
                let desk = DeskStore(dataRoot: dataRoot)
                let state = locating ? try await desk.replayedStateUnlocked(remember: false) : try await desk.liveState()
                let alias = String(name.dropFirst(5))
                guard let item = state.items.first(where: { $0.alias == alias }) else { return nil }
                let handle: [String: JSONValue] = ["handle": .string(item.handle)]
                switch verb {
                case nil: return open(.record(tool: "desk_read", input: handle, title: item.title))
                case "more": return .action(.open(.record(tool: "desk_read",
                    input: handle.merging(["detail_offset": .int(0)]) { a, _ in a }, title: item.title)))
                case "note": return .action(.perform(tool: "desk_note", input: handle, title: "Note on " + name, textField: "text", isEffect: true))
                case "done": return .action(.perform(tool: "desk_set_status", input: handle.merging(["status": .string("done")]) { a, _ in a },
                                                     title: name + " done", textField: nil, isEffect: true))
                case "drop": return .action(.perform(tool: "desk_close", input: handle.merging(["canceled": .bool(true),
                    "reason": .string("dropped")]) { a, _ in a }, title: name + " dropped", textField: nil, isEffect: true))
                case "status": return .action(.perform(tool: "desk_set_status", input: handle, title: "Status of " + name, textField: "status", isEffect: true))
                default: return nil
                }
            }
            if verb == nil, name.hasPrefix("chat.") || UUID(uuidString: name) != nil || name == scope.lowercased() {
                let id = name.hasPrefix("chat.") ? try Int(name.dropFirst(5)).flatMap { n in try withNames(workspace: workspace, dataRoot, { $0.id("chat",
                    n) }) } : raw
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if let id, let row = try HumanConversationIndex.rows(dataRoot: dataRoot).first(where: {
                    $0["id"]?.stringValue.flatMap({ $0.isEmpty ? nil : $0 })?.caseInsensitiveCompare(id) == .orderedSame
                }), let session = row["id"]?.stringValue.flatMap({ $0.isEmpty ? nil : $0 }) {
                    return open(.record(tool: "chat_conversations", input: ["conversation_session_id": .string(session)],
                                        title: row["title"]?.stringValue.flatMap({ $0.isEmpty ? nil : $0 }) ?? "Conversation"))
                }
            }
            if verb == nil, let n = browserBookmarkNumber(name),
               let id = try withNames(workspace: workspace, dataRoot, { $0.id("browser.tab", n) }),
               let page = browserPages.first(where: { AgentWorkspaceNavigation.placeIdentity($0) == id }) {
                return .action(.open(page))
            }
            if let slug = try withNames(workspace: workspace, dataRoot, { book in
                book.slugs[name] ?? book.slugs.values.first { $0.name.caseInsensitiveCompare(raw.trimmingCharacters(
                    in: .whitespacesAndNewlines)) == .orderedSame }
            }) {
                let bot = slug.id.lowercased().hasPrefix("bot:") ? String(slug.id.dropFirst(4)) : nil
                switch (verb, bot) {
                case (nil, _): return open(.record(tool: "agent_read", input: ["agent": .string(slug.id)], title: slug.name))
                case ("say", _):
                    if case .record("agent_read", let input, _)? = currentPlace,
                       case .string(let agent)? = input["agent"], agent.caseInsensitiveCompare(slug.id) == .orderedSame {
                        let conversation: String? = if case .string(let label)? = input["conversation"] { label } else { nil }
                        return .action(.message(agent: agent, conversation: conversation, name: slug.name))
                    }
                    return .action(.message(agent: slug.id, conversation: nil, name: slug.name))
                case ("run", let id?): return .action(.perform(tool: "bot_run_once", input: ["id": .string(id)], title: "Run " + slug.name, textField: nil,
                    isEffect: true))
                default: return nil
                }
            }
            guard verb == nil else { return nil }
            name = AppDoorNames.resolve(name)
            if let view = views[name] { return name == "home" ? .action(.open(.home)) : open(view) }
            let area = placeNames[name] ?? name
            if AgentWorkspaceEnvironment.destinations.contains(where: { $0.id == area }) { return open(.area(area)) }
            return nil
        } catch { return .page(nameFailure(error)) }
    }
}
