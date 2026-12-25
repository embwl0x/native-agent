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
        let moving = open.rows.filter { $0.moving != nil }.sorted { ($0.mark.at, $0.key) > ($1.mark.at, $1.key) }
        let underway = Set(moving.map(\.key))
        let candidates = work.rows.filter { !underway.contains($0.key) }
        var selected = IndexSet()
        for kind in [WorkMatter.Priority.person, .returned, .decision, .slipping] {
            if let i = candidates.firstIndex(where: { $0.priority == kind }) { selected.insert(i) }
        }
        for (i, row) in candidates.enumerated() where selected.count < 4 && row.changed && !row.needsLook { selected.insert(i) }
        for i in candidates.indices.prefix(4) where selected.count < 4 { selected.insert(i) }
        let shown = selected.map { i in
            let row = candidates[i]
            return WorkRow(key: row.key, mark: row.mark, text: row.line(now, short: !audience.limited))
        }
        let told = moving.prefix(4).map { WorkRow(key: $0.key, mark: $0.mark, text: $0.moving ?? "") }
        var lines: [String] = []
        if !told.isEmpty {
            let rest = moving.count > told.count ? ["+\(moving.count - told.count)"] : []
            lines.append("Moving now · " + (told.map(\.text) + rest).joined(separator: "; "))
        }
        lines += shown.map(\.text)
        if candidates.count > shown.count { lines.append("+\(candidates.count - shown.count) more") }
        if work.seenReturns > 0 { lines.append("Seen returns awaiting judgment · \(work.seenReturns)") }
        if !work.gaps.isEmpty {
            let more = work.gaps.count > 4 ? " +\(work.gaps.count - 4) more" : ""
            lines.append("unexamined: " + work.gaps.prefix(4).joined(separator: ", ") + more)
        }
        var parts: [String] = []
        if !lines.isEmpty { parts.append("Ongoing work · app {page:\"home\", item:\"desk\"}\n" + lines.joined(separator: "\n")) }
        if !audience.limited, let other = homeNews(workspace: workspace, world: world, seen: seen, dataRoot: dataRoot, scope: scope, now: now) {
            parts.append(other)
        }
        let pending = (told + shown).filter { seen?.marks[$0.key] != $0.mark }
        let canSave = seen?.problem == nil && !workspace.previewing && workspace.turn?.doorPreview == nil
        return PreparedWorkspaceGlance(parts.joined(separator: "\n")) { delivered in
            guard canSave else { return }
            WorkRow.acknowledge(pending.filter { delivered.contains($0.text) }, root: dataRoot, at: now)
        }
    }

    private static func homeNews(workspace: WorkspaceOperation, world: AgentWorld, seen: Seen?, dataRoot: URL,
                                 scope: String?, now: Date) -> String? {
        do {
            let person = names(dataRoot).person
            if let problem = seen?.problem { return "Home glance — " + problem }
            let changed = try glanceChanges(workspace: workspace, world, dataRoot: dataRoot, person: person, now: now,
                                            since: seen, excluding: scope)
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
            let visit = workspace.turn.flatMap(UserTurnStamp.visit)
            let day = try daySoFar(world, visit: visit, root: dataRoot)
            guard !changed.isEmpty || !waits.isEmpty || !mine.isEmpty || !unread.isEmpty || day != nil else { return nil }
            var parts = ["Home glance (no calendar, mail or front app) — \(freshness(world))."]
            if let day { parts.append(day) }
            if seen != nil, !changed.isEmpty {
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

    private static func daySoFar(_ world: AgentWorld, visit: UserTurnStamp.Visit?, root: URL) throws -> String? {
        let read = #"app {page:"home",item:"today"}"#
        let pointer = visit == nil ? read : (visit?.previous == nil ? "Today" : "Since we spoke") + " (sessions, results, trouble): " + read
        guard let rows = world.today?.conversations, let last = rows.first?.activity.last,
              let first = rows.map({ $0.activity.first }).min() else {
            guard visit != nil, try MemoryPolicyGate.crossSessionRecallEnabled(dataRoot: root) else { return nil }
            return pointer
        }
        let theirs = rows.reduce(0) { $0 + $1.activity.theirs }
        let mine = rows.reduce(0) { $0 + $1.activity.mine }
        let clock = DateFormatter()
        clock.dateFormat = "HH:mm"
        return "Today \(clock.string(from: first))–\(clock.string(from: last)): \(rows.count) chats (\(world.dayDoors.joined(separator: ", "))), "
            + "\(theirs) in, \(mine) mine. " + pointer
    }
}
