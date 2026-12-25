import Foundation
import PersistenceCore
import MacNerves
// Blueprint: | `AgentScreen+LifeRooms.swift` | Render Life rooms and bind their named actions |

extension AgentScreen {
    package static func notedLifeRead(_ name: String, _ result: JSONValue, dataRoot: URL) -> JSONValue {
        let row = JSONValue.objectOrEmpty(result)
        guard row["status"] == .string("completed"), case .int? = row["count"] else { return result }
        if name == "calendar", row["day"] == .string("today"), case .string(let start)? = row["range_start"], case .int(let total)? = row["total"] {
            AgentReadBadges.shared.note(name, "\(total) in day beginning " + start, dataRoot: dataRoot)
        }
        if name == "reminders", row["include_completed"] == .bool(false),
           case .string(let start)? = row["due_start"],
           case .int(let due)? = row["today"]?.objectValue?["count"],
           case .int(let overdue)? = row["overdue"]?.objectValue?["count"] {
            AgentReadBadges.shared.note(name, "Due day beginning " + start + ": \(due) · earlier: \(overdue)", dataRoot: dataRoot)
        }
        return result
    }

    static func lifeRoom(workspace: WorkspaceOperation, _ place: AgentWorkspaceLocation, projection: WorkspacePage, status: JSONValue, dataRoot: URL,
        scope: String) async -> String? {
        let tool: String, receipt: JSONValue?
        var shown = projection
        switch place {
        case .record(let name, _, _):
            tool = name
            receipt = JSONValue.objectOrEmpty(projection.content)["action_receipt"]
        case .receipt(let name, _, let value, _):
            tool = name; receipt = value
            if AgentWorkspaceLife.room(for: name) == "music" { shown = await AgentWorkspaceLife.project(workspace: workspace, tool: name, input: [:],
                result: value,
                dataRoot: dataRoot) }
        case .page(let inner, _):
            return await lifeRoom(workspace: workspace, inner, projection: projection, status: status, dataRoot: dataRoot, scope: scope)
        default: return nil
        }
        guard let room = AgentWorkspaceLife.room(for: tool) else { return nil }
        if case .receipt = place, tool.hasPrefix("mac_") { return nil }
        let readStatus = tool == "music.control" ? (JSONValue.objectOrEmpty(shown.content)["status"] ?? status) : status
        var lines = textRoom(workspace: workspace, room, place: place, projection: shown, status: readStatus, dataRoot: dataRoot, scope: scope).components(
            separatedBy: "\n")
        if let receipt {
            let row = JSONValue.objectOrEmpty(receipt)
            let what = ["title", "action_performed", "playlist", "track"].lazy.compactMap { key -> String? in
                if case .string(let text)? = row[key], !text.isEmpty { return text } else { return nil }
            }.first
            let reply = ToolResult(receipt)
            let outcome = reply.outcome
            let label: String, said: String
            switch outcome {
            case .succeeded:
                label = "DONE"; said = "✓ " + (what.map { "done: " + $0 } ?? "done")
            case .failed, .refused, .cancelled, .timeout:
                label = "RESULT"; said = failureFace(receipt)
            case .unknown:
                label = "STATUS"
                said = failureFace(receipt)
            }
            lines.insert(pad(label, 10) + (outcome == .succeeded ? clip(said, 100) : said), at: min(1, lines.count))
        }
        if ["mac_calendar_calendars", "mac_calendar_free_busy"].contains(tool) {
            let details: JSONValue = if !shown.items.isEmpty {
                .array(shown.items.dropFirst(shown.page * 8).prefix(8).map(\.content))
            } else { shown.content }
            if let text = try? details.serialize(pretty: true) { lines.append("Calendar details:\n" + text) }
        }
        return lines.joined(separator: "\n")
    }
}

extension AgentScreen {
    static let itemPages = AgentRoomCache<String>(lasting: true)

    static func opening(_ action: AgentWorkspaceAction) -> Bool {
        switch action {
        case .open(.record("app", let input, _)) where input["find"] != nil: return false
        case .open, .openArrival: return true
        case .perform(_, _, _, _, let isEffect): return !isEffect
        default: return false
        }
    }
}
