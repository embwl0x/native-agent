import Foundation
import NativeAgentShared
import MacNerves
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
// Blueprint: | `AgentScreen+Rooms.swift` | Route named rooms and resolve their bound actions |

extension AgentScreen {
    static func room(workspace: WorkspaceOperation, _ location: AgentWorkspaceLocation, dataRoot: URL, scope: String, issue: String? = nil,
        value: JSONValue? = nil,
        projection: WorkspacePage? = nil,
                     observed: ((AgentWorld, Date, Set<String>) -> Void)? = nil) async -> String? {
        if let comms = await commsRoom(workspace: workspace, location, value: value, projection: projection, dataRoot: dataRoot, scope: scope,
            issue: issue) { return comms }
        if let read = await buildRecordRoom(workspace: workspace, location, value: value, projection: projection, dataRoot: dataRoot, scope: scope,
            issue: issue) { return read }
        let now = Date(), person = names(dataRoot).person
        switch location {
        case .record("agent_read", let input, _):
            guard case .string(let agent)? = input["agent"], Set(input.keys).isSubset(of: ["agent", "conversation"]) else { return nil }
            if let issue { return screen([agent, "unavailable"], [[issue]], verbs: []) }
            if agent.lowercased().hasPrefix("bot:"), let id = UUID(uuidString: String(agent.dropFirst(4))) {
                return helperRoom(workspace: workspace, id, dataRoot: dataRoot, person: person, now: now)
            }
            let label: String? = if case .string(let value)? = input["conversation"] { value } else { nil }
            return await personRoom(workspace: workspace, agent, label: label, dataRoot: dataRoot, person: person, scope: scope, now: now,
                observed: observed)
        case .record("desk_read", let input, _):
            guard case .string(let handle)? = input["handle"], Set(input.keys) == ["handle"] else { return nil }
            if let issue { return screen([handle, "unavailable"], [[issue]], verbs: []) }
            guard let value, let projection else { return nil }
            return await deskItemRoom(workspace: workspace, value, projection: projection, dataRoot: dataRoot, scope: scope, now: now)
        case .record("chat_conversations", let input, let title):
            guard case .string(let id)? = input["conversation_session_id"], input.count == 1 else { return nil }
            return await chatRoom(workspace: workspace, id, title: title, dataRoot: dataRoot, person: person, scope: scope, issue: issue, value: value,
                now: now)
        case .area("ongoing"):
            return await deskRoom(workspace: workspace, dataRoot: dataRoot, person: person, now: now)
        case .area("computer"):
            return await macRoom(bodyField: workspace.bodyField, dataRoot: dataRoot, person: person, now: now)
        case .area("helpers"):
            return await helpersRoom(workspace: workspace, dataRoot: dataRoot, person: person, now: now)
        case .people(page: 0):
            return await peopleRoom(workspace: workspace, dataRoot: dataRoot, scope: scope, now: now, observed: observed)
        case .conversations(let page):
            return await conversationsRoom(workspace: workspace, dataRoot: dataRoot, person: person, scope: scope, now: now, page: page)
        case .area("files"), .area("code"): return await buildRoom(workspace: workspace, location, dataRoot: dataRoot, now: now)
        case .record("browser.chrome_snapshot", let input, _): return tabRoom(workspace: workspace, input, dataRoot: dataRoot, scope: scope, issue: issue,
            now: now)
        case .area("browser"): return browserRoom(workspace: workspace, dataRoot: dataRoot, scope: scope, person: person, now: now)
        case .record(AgentWorkspaceKnowledge.webSearchTool, _, _):
            guard let value, let projection else { return nil }
            let reply = ToolResult(value)
            let failed = issue != nil || reply.carriesFailureEvidence
            if failed { return screen(["RESEARCH", value.objectValue?["status"]?.stringValue ?? "failed"],
                                      [[failureFace(value)], section("GAPS", pageGaps(projection.content))], verbs: []) }
            return textRoom(workspace: workspace, "research", place: location, projection: projection,
                            status: .string(failed ? "failed" : "ok"), dataRoot: dataRoot, scope: scope, now: now)
        default: return nil
        }
    }

    package static func names(_ dataRoot: URL) -> (agent: String, person: String) {
        let profile = (try? Data(contentsOf: dataRoot.appendingPathComponent("memory/profile.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        return (clip((profile["name"] as? String).trimmedNonEmpty ?? "Agent", 40), clip((profile["userName"] as? String).trimmedNonEmpty ?? "Your person", 40))
    }

    static func screen(_ header: [String], _ sections: [[String]], verbs: [(String, String)], back: String = "Back: home.",
                       verbWidth: Int = 22, omitEmptyHeader: Bool = false) -> String {
        let rule = String(repeating: "─", count: 61)
        var lines = [header.map { clip($0, 60) }.filter { !omitEmptyHeader || !$0.isEmpty }.joined(separator: " · ")]
        for part in sections where !part.isEmpty { lines.append(rule); lines += part }
        lines.append(rule)
        let width = min(verbWidth, (verbs.map(\.0.count).max() ?? 0) + 2)
        lines += section("DO", verbs.map { pad(UntrustedText.neutralized($0.0), width) + UntrustedText.neutralized($0.1) })
        lines.append(back)
        return lines.joined(separator: "\n")
    }

    static func namedAction(workspace: WorkspaceOperation, _ name: String, dataRoot: URL, scope: String = "") throws -> AgentWorkspaceAction? {
        try withNames(workspace: workspace, dataRoot) { _ in () }
        if let action = AgentNamed.shared.action(dataRoot, name, scope: scope) { return action }
        guard let dot = name.lastIndex(of: "."), let n = Int(name[name.index(after: dot)...]),
              let place = try itemPlace(workspace: workspace, String(name[..<dot]), n, dataRoot: dataRoot) else { return nil }
        return .open(place)
    }
}
