import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AgentScreenRooms+Core.swift` | `AgentScreen`: `familyRoom`, `coreAction`, `coreProjection` |

extension AgentScreen {
    struct Family {
        let name: String
        let about: String
        let tool: String

        func contains(_ name: String) -> Bool {
            name == tool || ((tool.hasSuffix("_") || tool.hasSuffix(".")) && name.hasPrefix(tool))
        }
    }

    static let families: [Family] = [
        .init(name: "contacts", about: "people in Contacts", tool: "contacts_"),
        .init(name: "notes", about: "Apple Notes", tool: "notes."),
        .init(name: "music", about: "Music: playing, library, playlists", tool: "music."),
        .init(name: "clipboard", about: "the Mac clipboard", tool: "clipboard_"),
        .init(name: "images", about: "make a picture", tool: "image_generate"),
    ]

    static func familyRoom(workspace: WorkspaceOperation, _ raw: String, catalog: AgentWorkspace.Catalog) async throws -> String? {
        let name = AppDoorNames.resolve(raw)
        guard let family = families.first(where: { $0.name == name }) else { return nil }
        let tools = try await catalog().compactMap { schema -> (schema: LLMToolSchema, action: String)? in
            guard family.contains(schema.name), let action = workspace.ports.tools.appAction(schema.name) else { return nil }
            return (schema, action)
        }.sorted { $0.schema.name < $1.schema.name }
        let shown = tools.prefix(8)
        var rows: [String] = [], verbs: [(String, String)] = []
        for (schema, action) in shown {
            let schemaValue = try JSONValue.parse(schema.parametersJSON)
            let args = try ToolSignature.argumentNames(schema: schemaValue.foundationObject)
            rows.append(clip(sentence(schema.description), 90))
            let needs = args.required.isEmpty ? "needs nothing" : "needs " + args.required.joined(separator: ", ")
            let also = args.optional.isEmpty ? "" : " · also " + args.optional.prefix(4).joined(separator: ", ")
                + (args.optional.count > 4 ? " +\(args.optional.count - 4)" : "")
            rows.append("    " + clip("app " + action + " · " + needs + also, 100))
            let example = try ToolSignature.example(schemaValue, name: "args").serialize(pretty: false)
            verbs.append(("app {\"action\":\"\(action)\",\"args\":\(example)}", "one call"))
        }
        if tools.count > shown.count {
            rows.append("+\(tools.count - shown.count) more · app {\"find\":\"\(family.name)\"}")
        }
        return screen([family.name.uppercased(), family.about, tools.isEmpty ? "not available here" : "\(tools.count) actions"],
            [tools.isEmpty ? ["no actions from this family are exposed in this session"] : rows],
            verbs: verbs.isEmpty ? [("home", "back to your home screen")] : verbs)
    }
}

extension AgentScreen {
    static let coreDestinations: [AgentWorkspaceDestination] = [
        .init(id: "notify", title: "Notify", summary: "Send a notification now to this Mac or the paired phone; no read.",
              tool: nil, tools: ["mac_notify", "mobile_notify"]),
        .init(id: "status", title: "Status", summary: "Health: doctor, Telegram, Mac. Turns: app {action:\"trace.recent\"}; time: app {action:\"time.now\"}.",
              tool: nil, tools: ["system_info"]),
        .init(id: "activity", title: "Activity", summary: "On-device app use and duration; read only when asked.",
              tool: nil, tools: ["activity_query"]),
    ]

    static let coreReadTools: Set<String> = ["system_info", "trace_receipts", "time_now", "activity_query"]

    static let coreRooms: [String: String] = ["app": "status", AgentWorkspaceKnowledge.webSearchTool: "research"]

    static func coreAction(tool: String) -> AgentWorkspaceButton? {
        func read(_ label: String) -> AgentWorkspaceButton { .init(label: label, action: .open(.record(tool: tool, input: [:], title: label))) }
        switch tool {
        case "mac_notify", "mobile_notify":
            let label = tool == "mac_notify" ? "Mac notification" : "Phone notification"
            return .init(label: label, action: .perform(tool: tool, input: ["title": .string("NativeAgent")], title: label,
                                                        textField: "message", isEffect: true), needsText: true)
        case "system_info": return read("System info for this Mac")
        case "activity_query":
            return .init(label: "Today", action: .open(.record(tool: tool, input: ["range": .string("today")], title: "Activity today")))
        default: return nil
        }
    }

    static func coreProjection(tool: String, input: [String: JSONValue], result: JSONValue) -> WorkspacePage? {
        guard tool == "app", input["item"] == .string("doctor"), case .object(let read) = result,
              case .object(let row)? = read["item"], row["checks"] != nil else { return nil }
        let checks = JSONValue.objectArray(row["checks"])
        let bad = checks.filter { $0["status"]?.nonemptyString != "ok" }
        let overall = row["overall_status"]?.nonemptyString ?? row["active_path_status"]?.nonemptyString ?? row["status"]?.nonemptyString ?? "unknown"
        let items = (bad + checks.filter { $0["status"]?.nonemptyString == "ok" }).map { check in
            var content = check
            content["summary"] = check["detail"] ?? .null
            var actions: [AgentWorkspaceButton] = []
            if case .object(let remedy)? = check["remedy"],
               case .object(let call)? = remedy["next_call"], let tool = call["tool"]?.nonemptyString,
               case .object(let input)? = call["input"] {
                actions.append(.init(label: "Repair", action: .perform(tool: tool, input: input,
                    title: check["title"]?.nonemptyString ?? "Repair", textField: nil, isEffect: true)))
            }
            let title = check["title"]?.nonemptyString ?? check["id"]?.nonemptyString ?? "Check"
            let status = check["status"]?.nonemptyString ?? "?"
            let owner = check["owner"]?.nonemptyString.map { " · owner " + $0 } ?? ""
            return AgentWorkspaceItem(title: title + " · " + status + owner, content: .object(content), actions: actions)
        }
        return .init(title: "Doctor", content: .object(["status": .string("ok"),
            "message": .string("Last report · Overall \(overall): \(checks.count - bad.count) of \(checks.count) checks ok.")]), items: items,
            actions: [.init(label: "Refresh report", action: .open(.record(tool: tool, input: input, title: "Doctor")))])
    }
}
