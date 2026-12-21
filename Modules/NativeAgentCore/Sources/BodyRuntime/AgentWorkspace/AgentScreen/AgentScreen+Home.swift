import Foundation
import SenseCore
import NativeAgentCore
import MacNerves
import MindCore
import PersistenceCore
import DeskCore
import NativeAgentShared
// Blueprint: | `AgentScreen+Home.swift` | Render Home and acknowledge the readings it shows |

extension AgentScreen {
    private static let homeFooter = [
        "Open: app {item:\"desk.4\"} or {item:\"mail\"}; text: args. Also: people, conversations, arrivals, mac.",
        "Face links page:home/<item> open with app {page:\"home\", item:\"<item>\"}; "
            + "page:desk/<handle> with app {page:\"desk\", item:<handle>}.",
        "Job rows: agent.read {job:<row id without job:>}. Queue: queue.done {id:<row id>} marks a step done and queue.drop {id:<row id>} lets it go.",
        "Blocked steps: desk.wait {handle:<page:desk handle>, on:<card, message or debt id>}. Peer elevation: Trust > Connected agents.",
        "Repair: repair.let_go {id:<row id>, reason}.",
        "Find: app {page:\"home\", find:\"…\"}.",
    ]

    static func home(workspace: WorkspaceOperation, dataRoot: URL, scope: String, browserPages: [AgentWorkspaceLocation],
                     now: Date = Date(), markSeen: Bool = true) async -> String {
        let audience = WorkAudience(workspace, scope: scope, root: dataRoot)
        if audience.limited {
            let scoped = await ongoing(workspace: workspace, dataRoot: dataRoot, scope: scope)
            return ([scoped] + homeFooter).joined(separator: "\n")
        }
        var sharedFace: PartFace?
        var tableReadings: [String: PartFace.TableReading] = [:]
        do {
            let layout = SurfaceLayoutStore.layout(dataRoot: dataRoot)
            let (agent, person) = names(dataRoot)
            let world = await readWorld(workspace: workspace, dataRoot, now: now)
            let face = try await HomeFace.door(dataRoot: dataRoot)
            sharedFace = face
            var visible = face.sections.filter { $0.id != "changed" }
            tableReadings = await NativeAgentEngine.forRoot(dataRoot).tableTextReadings(
                for: PartFace(sections: visible), includeStandingTable: false)
            let seen = await lastSeen(dataRoot)
            let presence = PersonPresence.read(dataRoot: dataRoot, now: now)
            let connected = BrowserConnectionMirror.connected
            let page = ChromePageMirror.page(tab: nil, dataRoot: dataRoot, session: scope)
            var marks = try worldMarks(workspace: workspace, world, dataRoot: dataRoot, person: person, now: now)
            try preserveUnreadMarks(&marks, seen: seen, world: world, workspace: workspace, dataRoot: dataRoot)
            var shown: [String: Mark] = [:]
            if let transition = presence.transition {
                let word = transition.here ? " here" : " away"
                shown["home:presence"] = Mark(fp: word, line: person + word, at: now.timeIntervalSince1970, what: transition.here ? "here" : "away")
            }
            if let connected {
                shown["home:browser"] = Mark(fp: connected ? "on" : "off",
                    line: "browser: " + (connected ? person + "'s Chrome connected" : "Chrome not connected"), at: now.timeIntervalSince1970,
                    what: connected ? "connected" : "not connected")
            } else {
                marks["home:browser"] = seen?.marks["home:browser"]
            }
            for name in ["calendar", "reminders"] {
                let words = AgentReadBadges.shared.latest(name, dataRoot: dataRoot)
                    .flatMap { Calendar.current.isDate($0.at, inSameDayAs: now) ? $0.words : nil }
                    ?? ""
                shown["home:" + name] = Mark(fp: words, line: words.isEmpty ? "" : name + ": " + words, at: now.timeIntervalSince1970,
                    what: "read")
            }
            let tabs: [(id: String, title: String)] = page.map { [("tab:" + String($0.tab), tabTitle($0))] }
                ?? browserPages.compactMap { place in AgentWorkspaceNavigation.placeIdentity(place).map { ($0, place.title) } }
            let ownTabs = "home:tab:" + scope + "\u{0}"
            for (name, mark) in seen?.marks ?? [:] where name.hasPrefix("home:tab:") && !name.hasPrefix(ownTabs)
                && now.timeIntervalSince1970 - mark.at < 86_400 { shown[name] = mark }
            for tab in tabs {
                shown[ownTabs + tab.id] = Mark(fp: "open", line: "", new: "browser tab opened: " + clip(tab.title, 40),
                                                   gone: "browser tab closed: " + clip(tab.title, 40), at: now.timeIntervalSince1970)
            }
            let baseline = seen?.marks.keys.contains { $0.hasPrefix("home:") } == true
            if baseline { marks.merge(shown) { a, _ in a } }
            let changed = changes(since: seen, now: marks, excluding: scope)
            if !baseline { marks.merge(shown) { a, _ in a } }

            let outside: Set<String> = ["people", "helpers", "senses", "elsewhere", "places", "mac"]
            let book = try withNames(workspace: workspace, dataRoot) { $0 }
            let told = tell(changed, limit: 5, width: 70, book: book)
            let showsChanged = layout.contentNames("home", profile: SurfaceLayoutStore.profile).contains("changed")
            var acknowledged: Set<String> = presence.transition == nil ? [] : ["home:presence"]
            if showsChanged { acknowledged.formUnion(told.names) }
            let compared = PartFace(sections: visible.filter { outside.contains($0.id) }).text(tableReadings: tableReadings)
            var same: String?
            let outsideUnsettled = visible.filter { outside.contains($0.id) }.flatMap(\.rows).contains {
                $0.tone == .failed || $0.tone == .attention
            }
            if markSeen, changed.isEmpty, !outsideUnsettled, let whole = AgentMemo.shared.shownHome(
                dataRoot.standardizedFileURL.path + "\u{0}" + scope, rows: compared, now: now.timeIntervalSince1970, within: 120) {
                visible.removeAll { outside.contains($0.id) }
                same = "SAME · people, helpers, places and Mac as on the home you saw " + age(now.timeIntervalSince1970 - whole) + " ago"
            }
            let rule = String(repeating: "─", count: 61)
            let drawn = PartFace(sections: visible)
            var lines = drawn.tableBoundaries(tableReadings) + [agent.uppercased() + " · Snapshot as of " + now.formatted(.iso8601), rule]
            if let problem = seen?.problem { lines.append(problem) }
            else if let seen {
                lines.append("since you looked \(age(now.timeIntervalSince1970 - seen.at)) ago: "
                    + (changed.isEmpty ? "no changes" : "\(changed.count) change\(changed.count == 1 ? "" : "s")"))
            }
            if showsChanged {
                lines += section("CHANGED", ["Tracked home records since last look; not all activity."] + told.lines.map { "● " + $0 })
            }
            let body = drawn.text(door: true, tableReadings: tableReadings, includeTableBoundaries: false)
            lines.append(body)
            if visible.contains(where: { $0.id == "working" }) {
                let count = world.work.count(where: \.working)
                if count > 10 { lines.append("Working · \(count - 10) unexamined beyond ten · app {page:\"home\", item:\"desk\"}") }
            }
            if markSeen, !workspace.previewing, workspace.turn?.doorPreview == nil, seen?.problem == nil,
               !world.pending.contains("work"), !world.unread.contains("work"),
               let working = visible.first(where: { $0.id == "working" }) {
                let rows = working.rows.compactMap { row -> WorkRow? in
                    guard let job = world.work.first(where: { "job:" + $0.id == row.id && $0.working }),
                          row.title == job.title, row.value == job.status,
                          let line = body.split(separator: "\n").first(where: {
                              ($0.contains("(row " + row.id + ")") || $0.contains("(row " + row.id + ","))
                                  && $0.contains(job.title) && $0.contains(job.status)
                          }) else { return nil }
                    return WorkRow(key: audience.prefix + row.id, mark: job.mark, text: String(line))
                }
                workspace.turn?[WorkDelivery.self]?.offer(rows)
            }
            if let same { lines.append(same) }
            lines.append(freshness(world))
            if let failure = layout.failure { lines.append(failure.localizedDescription) }
            lines.append(person + ": " + presence.line)
            if let mode = UserDefaults.standard.string(forKey: "nativeagent.viewMode") {
                lines.append(mode.capitalized + " view")
            }
            if let tab = webTabCell(workspace: workspace, dataRoot: dataRoot, scope: scope, now: now) {
                lines.append("This chat's browser · " + tab)
            } else if !browserPages.isEmpty {
                let open = Set(browserPages.compactMap(AgentWorkspaceNavigation.placeIdentity))
                let tabs = try withNames(workspace: workspace, dataRoot) { book in
                    try browserPages.prefix(3).compactMap { page -> String? in
                        guard let id = AgentWorkspaceNavigation.placeIdentity(page) else { return nil }
                        return "browser.tab\(try book.number("browser.tab", id: id, existing: { open })) \"\(clip(page.title, 24))\""
                    }
                }
                lines.append("This chat's browser · " + tabs.joined(separator: ", "))
            }
            do {
                let room = try await BodyField.require(workspace.bodyField).macRoom(dataRoot)
                lines.append((["This Mac"] + macFront(person, room: room, now: now)
                    + ["app {page:\"home\", item:\"mac\"}"]).joined(separator: " · "))
            } catch { lines.append("This Mac · " + nameFailure(error)) }
            lines.append(rule)
            lines += homeFooter
            if visible.contains(where: { $0.id == "people" }) {
                for contact in world.contacts {
                    if let slug = book.slugs.first(where: { $0.value.id == contact.id })?.key { acknowledged.insert(slug) }
                    acknowledged.insert("health:" + world.healthID(for: contact, record: latest(contact, records: world.records)))
                }
            }
            if visible.contains(where: { $0.id == "helpers" }) {
                for bot in world.bots {
                    if let slug = book.slugs.first(where: { $0.value.id == "bot:" + bot.id.uuidString })?.key { acknowledged.insert(slug) }
                }
            }
            if visible.contains(where: { $0.id == "places" }) {
                let places = Set(layout.contentNames("places", profile: SurfaceLayoutStore.profile).map(AppDoorNames.resolve))
                for place in ["browser", "calendar", "reminders"] where places.contains(place) && (place != "browser" || connected != nil) {
                    acknowledged.insert("home:" + place)
                }
                if places.contains("browser"), let page { acknowledged.insert(ownTabs + "tab:" + String(page.tab)) }
            }
            if markSeen, seen.map({ $0.form == Seen.form }) ?? true || world.pending.isEmpty && world.unread.isEmpty {
                var read = world
                read.pending = []
                let drawn = try worldMarks(workspace: workspace, read, dataRoot: dataRoot, person: person, now: now, currentOnly: true)
                    .merging(shown) { a, _ in a }
                Self.markSeen(dataRoot, marks: marks, only: printed(acknowledged.filter { drawn[$0] != nil || marks[$0] == nil },
                                                                    in: lines.joined(separator: "\n")), now: now)
            }
            return lines.joined(separator: "\n")
        } catch {
            guard let face = sharedFace else { return nameFailure(error) }
            let failedLook = PartFace.Section(id: "changed", title: "Changed", rows: [
                .init(id: "changed.failed", title: "This Home look is incomplete", detail: nameFailure(error), tone: .failed),
            ])
            return PartFace(title: face.title, line: face.line,
                sections: [failedLook] + face.sections.filter { $0.id != "changed" }, opened: face.opened)
                .text(door: true, tableReadings: tableReadings)
                + "\nNothing was marked seen.\n" + homeFooter.joined(separator: "\n")
        }
    }

    static func section(_ label: String, _ rows: [String]) -> [String] {
        let width = max(10, label.count + 1)
        return rows.enumerated().map { ($0.offset == 0 ? pad(label, width) : String(repeating: " ", count: width)) + $0.element }
    }


    struct DeskSplit { var waiting: [DeskItem] = []; var active: [DeskItem] = []; var parked: [DeskItem] = []; var quietDays: Int? }

    static func deskSplit(
        _ state: DeskState,
        boardItems: [DeskItem]? = nil,
        plan: DeskSequencing.Plan? = nil,
        live: Set<String>,
        now: Date
    ) -> DeskSplit {
        let plan = plan ?? DeskSequencing.compute(state, now: now)
        let open = (boardItems ?? state.board.items).filter { $0.parent == nil && !$0.status.isTerminal }.sorted { $0.updatedAt > $1.updatedAt }
        var split = DeskSplit()
        split.waiting = state.items.filter(OwnerAttentionPolicy.waitsOnOwner).sorted { $0.updatedAt > $1.updatedAt }
        let waiting = Set(split.waiting.map(\.handle))
        for item in open where !waiting.contains(item.handle) {
            let running = !DeskParking.subtreeHandles(item.handle, in: plan.children).isDisjoint(with: live)
            if DeskParking.parking(item, plan: plan, live: running, now: now).parked { split.parked.append(item) }
            else { split.active.append(item) }
        }
        split.quietDays = split.parked.compactMap { DeskParking.lastTouch($0, in: plan.children) }.max()
            .map { Int(now.timeIntervalSince($0) / 86_400) }
        return split
    }

    static func owedRows(_ open: [Experience], person: String, now: Date) -> (agent: [String], person: [String]) {
        var agentRows: [String] = [], personRows: [String] = []
        for act in open.sorted(by: { $0.at > $1.at }) {
            guard RepairOwed.isOwed(act), let owed = act.owes["repair"] else { continue }
            let debt = RepairDebt(act).readout(act)
            let call = debt.nextCall.map { failureReason($0.recorded ?? $0.words) }
            let when = NativeTimestampFormat.parseISO8601FractionalFirst(act.updatedAt ?? act.at).map { " " + age(now.timeIntervalSince($0)) } ?? ""
            let what = failureReason(debt.title) + " " + (debt.state ?? "state unavailable")
                + when + " by " + failureReason(debt.owner ?? "owner not recorded")
            let release = " · or let go: app {action:\"repair.let_go\", args:{id:\"\(act.id)\", reason}}"
            if owed.to == "person" {
                personRows.append(pad("repair", 10) + what + " · ask \(person): " + (debt.tap ?? "?")
                    + " · " + failureReason(debt.words)
                    + (call.map { " · " + $0 } ?? "") + release)
            } else {
                agentRows.append(pad("repair", 10) + what + " · " + failureReason(debt.words) + (call.map { " · " + $0 } ?? "")
                    + (debt.tap.map { " · " + failureReason($0) } ?? "")
                    + release)
            }
        }
        let cap = 4
        return (Array(agentRows.prefix(cap)) + (agentRows.count > cap ? ["+\(agentRows.count - cap) more repairs unexamined"] : []),
                Array(personRows.prefix(cap)) + (personRows.count > cap ? ["+\(personRows.count - cap) unexamined for \(person)"] : []))
    }
}
