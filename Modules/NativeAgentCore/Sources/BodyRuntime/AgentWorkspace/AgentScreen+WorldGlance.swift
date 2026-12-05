import Dispatch
import Foundation
import SenseCore
import NativeAgentCore
import MindCore
import DeskCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `AgentScreen+WorldGlance.swift` | Render the current world glance without acknowledging it |

extension AgentScreen {

    /// Pin Home changes to the turn, but read part owners at assembly; never mark seen or include the user's screen/activity data.
    package static func glance(workspace: WorkspaceOperation, pages: PartFaces?, dataRoot: URL, scope: String?, turn: Date?, message: String) async -> PreparedWorkspaceGlance {
        async let parts: PreparedWorkspaceGlance = {
            let start = DispatchTime.now().uptimeNanoseconds
            let value = await AppActions.parts(message, pages: pages, dataRoot: dataRoot, turn: workspace.turn)
            TurnTraceBus.fireFromContext(kind: "context.glance.read", payload: .object([
                "read": .string("parts"), "elapsedMs": .int(Int64((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000))]), turn: workspace.turn)
            return value
        }()
        let homeStart = DispatchTime.now().uptimeNanoseconds
        let home = await homeGlance(workspace: workspace, dataRoot: dataRoot, scope: scope, turn: turn)
        TurnTraceBus.fireFromContext(kind: "context.glance.read", payload: .object([
            "read": .string("home"), "elapsedMs": .int(Int64((DispatchTime.now().uptimeNanoseconds - homeStart) / 1_000_000))]), turn: workspace.turn)
        let prepared = await parts
        return PreparedWorkspaceGlance([home, prepared.text].compactMap { $0 }.joined(separator: "\n"), delivered: prepared.delivered)
    }

    private static func homeGlance(workspace: WorkspaceOperation, dataRoot: URL, scope: String?, turn: Date?) async -> String? {
        let key = "home\u{0}" + dataRoot.standardizedFileURL.path + "\u{0}" + (scope ?? "-") + "\u{0}" + (turn.map { String($0.timeIntervalSince1970) } ?? "-")
        if turn != nil, let kept = AgentMemo.shared.glance(key) { return kept }
        let now = turn ?? Date()
        let text = await renderGlance(workspace: workspace, dataRoot: dataRoot, scope: scope, now: now)
        if turn != nil { AgentMemo.shared.keepGlance(key, text) }
        return text
    }

    static func renderGlance(workspace: WorkspaceOperation, dataRoot: URL, scope: String?, now: Date) async -> String? {
        do {
            let world = await readWorld(workspace: workspace, dataRoot, now: now)
            if !world.failures.isEmpty { return "Home glance unavailable. " + freshness(world) }
            let person = names(dataRoot).person
            let seen = await lastSeen(dataRoot)
            if let problem = seen?.problem { return "Home glance — " + problem }
            var marks = try worldMarks(workspace: workspace, world, dataRoot: dataRoot, person: person, now: now)
            for (name, mark) in seen?.marks ?? [:] where name.hasPrefix("home:") { marks[name] = mark }
            // Unread parts are named and keep their last-seen state; only desk says "gone", while a helper's running state belongs to its live part.
            try preserveUnreadMarks(&marks, seen: seen, world: world, workspace: workspace, dataRoot: dataRoot)
            let changed = changes(since: seen, now: marks, excluding: scope)
            // The user's to decide first, then the agent's: the same split as home.
            var waits: [String] = [], mine: [String] = []
            if let first = world.approvals.first {
                waits.append("approval \"" + clip(first.title, 28) + "\""
                    + (world.approvals.count > 1 ? " +\(world.approvals.count - 1)" : ""))
            }
            if let desk = world.desk {
                let waiting = desk.items.filter(OwnerAttentionPolicy.waitsOnOwner).sorted { $0.updatedAt > $1.updatedAt }
                waits += waiting.prefix(2).map { "desk." + $0.alias + " — " + clip($0.title, 28) }
                    + (waiting.count > 2 ? ["+\(waiting.count - 2) desk"] : [])
            }
            if world.asks > 0 { waits.append("inbox \(world.asks)" + (world.newestAsk.map { " — " + clip($0, 44) } ?? "")) }
            if world.reviews.count > 0 { mine.append("memories \(world.reviews.count)\(world.reviews.capped ? "+" : "")") }
            try withNames(workspace: workspace, dataRoot) { book in
                for contact in world.contacts where state(contact, record: latest(contact, records: world.records),
                                                          chat: nil, answered: world.answered, now: now).asks {
                    mine.append(book.slug(id: contact.id, name: contact.name) + " asks")
                }
            }
            let words = ["people": "people", "desk": "desk", "bots": "helpers", "approvals": "approvals",
                         "reviews": "memories to review"]
            let unread = world.unread.map { words[$0] ?? $0 }
            let day = daySoFar(world)
            guard !changed.isEmpty || !waits.isEmpty || !mine.isEmpty || !unread.isEmpty || day != nil else { return nil }
            var parts = ["Home glance — \(freshness(world))."]
            if let day { parts.append(day) }
            if let seen, !changed.isEmpty {
                let book = try withNames(workspace: workspace, dataRoot) { $0 }
                let shown = tell(changed, limit: 3, width: 44, book: book).lines
                parts.append("Since you looked: " + shown.joined(separator: " · ")
                    + (shown.last?.hasSuffix("…") == true ? "" : "."))
            }
            if !waits.isEmpty { parts.append("Waiting on " + person + ": " + waits.joined(separator: ", ") + ".") }
            if !mine.isEmpty { parts.append("Mine: " + mine.joined(separator: ", ") + ".") }
            if !unread.isEmpty { parts.append("Not read yet: " + unread.joined(separator: ", ") + ", so there may be news there.") }
            return parts.joined(separator: " ") + " (app {} for home)"
        } catch { return nameFailure(error) }
    }

    static func daySoFar(_ world: AgentWorld, pointer: Bool = true) -> String? {
        guard let rows = world.today?.conversations, let last = rows.first?.activity.last,
              let first = rows.map({ $0.activity.first }).min() else { return nil }
        let doors = world.dayDoors
        let theirs = rows.reduce(0) { $0 + $1.activity.theirs }
        let mine = rows.reduce(0) { $0 + $1.activity.mine }
        let clock = DateFormatter()
        clock.dateFormat = "h:mm a"
        return "My day so far: \(rows.count) conversations (\(doors.joined(separator: ", "))), "
            + "\(theirs) lines to me and \(mine) of mine, from \(clock.string(from: first)) to \(clock.string(from: last))."
            + (pointer ? " Each one: app {page:\"home\", item:\"today\"}." : "")
    }
}
