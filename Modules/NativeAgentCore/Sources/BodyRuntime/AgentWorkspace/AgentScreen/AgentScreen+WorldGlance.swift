import Dispatch
import Foundation
import SenseCore
import NativeAgentCore
import MindCore
import DeskCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `AgentScreen+WorldGlance.swift` | Show Desk through ongoing work, compare other Home news and acknowledge work only on delivery |

extension AgentScreen {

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
        return PreparedWorkspaceGlance(rendering: { named, matches in
            [home.text, prepared.rendered(without: named, matching: matches)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        }, delivered: { text in
            home.delivered?(text)
            prepared.delivered?(text)
        })
    }

    private static func homeGlance(workspace: WorkspaceOperation, dataRoot: URL, scope: String?, turn: Date?) async -> PreparedWorkspaceGlance {
        let audience = WorkAudience(workspace, scope: scope, root: dataRoot)
        let key = "home\u{0}" + dataRoot.standardizedFileURL.path + "\u{0}" + (scope ?? "-") + audience.prefix
            + (turn.map { String($0.timeIntervalSince1970) } ?? "-")
        if turn != nil, let kept = AgentMemo.shared.glance(key) { return kept }
        let prepared = await opening(workspace: workspace, dataRoot: dataRoot, scope: scope, now: turn ?? Date(), audience: audience)
        if turn != nil { AgentMemo.shared.keepGlance(key, prepared) }
        return prepared
    }

    static func renderGlance(workspace: WorkspaceOperation, dataRoot: URL, scope: String?, now: Date) async -> String? {
        let audience = WorkAudience(workspace, scope: scope, root: dataRoot)
        return await opening(workspace: workspace, dataRoot: dataRoot, scope: scope, now: now, audience: audience).text
    }

    private static func opening(workspace: WorkspaceOperation, dataRoot: URL, scope: String?, now: Date,
                                audience: WorkAudience) async -> PreparedWorkspaceGlance {
        var world = audience.limited
            ? await AgentWorld.checkedWork(workspace: workspace, root: dataRoot, audience: audience, now: now, opening: true)
            : await readWorld(workspace: workspace, dataRoot, now: now)
        let trusted = workspace.turn.map { !workspace.previewing && $0.doorPreview == nil && Presences.shown(to: $0) } == true
        if trusted, let turn = workspace.turn {
            var reading = await Presences.at(dataRoot).work(refresh: false)
            if !audience.limited, !world.pending.contains("elsewhere"), let chats = world.today?.asks {
                reading.presences += chats.presences.filter { $0.session != turn.verifiedSessionID }
            }
            world.presences = reading
            world.lastVisit = OwedAsk.lastVisit(turn)
        }
        let seen = lastSeen(dataRoot)
        let work = WorkReading(world: world, audience: audience, now: now, root: dataRoot, seen: seen, opening: true)
        let open = audience.limited && trusted
            ? WorkReading(world: world, audience: audience.opened, now: now, root: dataRoot, seen: seen, opening: true) : work
        var places: Set<String> = []
        let underway = open.rows.filter { $0.moving != nil }.sorted { ($0.mark.at, $0.key) > ($1.mark.at, $1.key) }
        let moving = underway.compactMap { row in row.moving.map { (row: row, now: $0) } }.filter { places.insert($0.now.place).inserted }
        let covered = Set(underway.map(\.key))
        let candidates = work.rows.filter { !covered.contains($0.key) && (audience.limited || $0.changed && !$0.own) }
        let own = work.rows.filter { $0.own && $0.changed }.map { WorkRow(key: $0.key, mark: $0.mark, text: "") }
        var selected = IndexSet()
        for kind in [WorkMatter.Priority.person, .returned, .decision, .slipping] {
            if let i = candidates.firstIndex(where: { $0.priority == kind }) { selected.insert(i) }
        }
        for (i, row) in candidates.enumerated() where selected.count < 4 && row.changed && !row.needsLook { selected.insert(i) }
        let shown = selected.map { i in
            let row = candidates[i]
            return WorkRow(key: row.key, mark: row.mark, text: row.line(now, short: !audience.limited))
        }
        var lines: [String] = [], doings: [String: Mark] = [:]
        if !moving.isEmpty {
            let named = moving.prefix(4).map { row -> String in
                guard let doing = row.now.doing else { return row.now.text }
                let name = Seen.told("moving:" + row.now.place)
                guard seen?.marks[name]?.fp != doing else { return row.now.text }
                doings[name] = Mark(fp: doing, line: "", at: now.timeIntervalSince1970)
                return row.now.text + ", " + doing
            }
            lines.append("Moving now · " + (named + (moving.count > 4 ? ["+\(moving.count - 4)"] : [])).joined(separator: "; "))
        }
        let movingLine = lines.first
        lines += shown.map(\.text)
        if !work.gaps.isEmpty {
            let more = work.gaps.count > 4 ? " +\(work.gaps.count - 4) more" : ""
            lines.append("unexamined: " + work.gaps.prefix(4).joined(separator: ", ") + more)
        }
        var parts: [String] = []
        if !lines.isEmpty { parts.append("Ongoing work · app {page:\"home\", item:\"desk\"}\n" + lines.joined(separator: "\n")) }
        let home = audience.limited ? nil : homeNews(workspace: workspace, world: world, seen: seen, dataRoot: dataRoot, scope: scope, now: now)
        if let home { parts.append(home.text) }
        let pending = shown.filter { seen?.marks[$0.key] != $0.mark }
        let canSave = seen?.problem == nil && !workspace.previewing && workspace.turn?.doorPreview == nil
        return PreparedWorkspaceGlance(parts.joined(separator: "\n")) { [doings] delivered in
            guard canSave else { return }
            WorkRow.acknowledge(pending.filter { delivered.contains($0.text) } + own, root: dataRoot, at: now)
            if let movingLine, !doings.isEmpty, delivered.contains(movingLine) {
                markSeen(dataRoot, marks: doings, only: Set(doings.keys), looked: false, now: now)
            }
            if let home, !home.told.isEmpty, delivered.contains(home.text) {
                markSeen(dataRoot, marks: home.told, only: Set(home.told.keys), looked: false, now: now)
            }
        }
    }

    private static func homeNews(workspace: WorkspaceOperation, world: AgentWorld, seen: Seen?, dataRoot: URL,
                                 scope: String?, now: Date) -> (text: String, told: [String: Mark])? {
        do {
            let person = names(dataRoot).person
            if let problem = seen?.problem { return ("Home glance — " + problem, [:]) }
            let (changed, marks) = try glanceChanges(workspace: workspace, world, dataRoot: dataRoot, person: person, now: now,
                                                     since: seen, excluding: scope)
            var told: [String: Mark] = [:]
            var waits: [String] = [], mine: [String] = []
            let waiting = world.waiting.matters
            if let first = waiting.first {
                waits.append((first.kind == .approval ? "approval " : "") + "\"" + clip(first.glanced(dataRoot: dataRoot), 44) + "\""
                    + (waiting.count > 1 ? " +\(waiting.count - 1)" : ""))
            }
            if let ask = waiting.last(where: { $0.kind == .inbox }), let since = NativeTimestampFormat.parseISO8601FractionalFirst(ask.since),
               now.timeIntervalSince(since) > 86_400 {
                waits.append("\"" + clip(ask.glanced(dataRoot: dataRoot), 28) + "\" open since " + String(ask.since.prefix(10)) + ", yours to take back")
            }
            if world.reviews.count > 0 { mine.append("memories \(world.reviews.count)\(world.reviews.capped ? "+" : "")") }
            try withNames(workspace: workspace, dataRoot) { book in
                for contact in world.contacts where state(contact, record: latest(contact, records: world.records),
                                                          chat: nil, answered: world.answered, now: now, dataRoot: dataRoot).asks {
                    mine.append(book.slug(id: contact.id, name: contact.name) + " asks")
                }
            }
            let words = ["people": "people", "desk": "desk", "bots": "helpers", "waiting": "what waits on " + person,
                         "reviews": "memories to review"]
            let unread = world.unread.map { words[$0] ?? $0 }
            var parts: [String] = []
            if seen != nil, !changed.isEmpty {
                let book = try withNames(workspace: workspace, dataRoot) { $0 }
                let (shown, names) = tell(changed, limit: 3, width: 44, book: book)
                for name in names {
                    if let mark = marks[name] { told[Seen.told(name)] = Mark(fp: mark.fp, line: "", at: now.timeIntervalSince1970) }
                }
                parts.append("Since you looked: " + shown.joined(separator: " · ")
                    + (shown.last?.hasSuffix("…") == true ? "" : "."))
            }
            if !waits.isEmpty { parts.append("Waiting on " + person + ": " + waits.joined(separator: ", ") + ".") }
            if !mine.isEmpty { parts.append("Mine: " + mine.joined(separator: ", ") + ".") }
            if !unread.isEmpty { parts.append("Not read yet: " + unread.joined(separator: ", ") + ", so there may be news there.") }
            return parts.isEmpty ? nil : (parts.joined(separator: " "), told)
        } catch { return (nameFailure(error), [:]) }
    }
}
