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
        "Open page:<page>/<item> with app {page, item}. Home takes {item} (desk.4, mail, people, conversations, arrivals, mac). Text goes in args.",
        "Use agent.read {job:<id without job:>}, desk.close {handle, reason} to mark done or queue.drop {id} to let go.",
        "desk.wait {handle, on} waits for a card, message, debt or row (\(DeskWaitRow.forms)). Peer elevation is in Trust > Connected agents.",
        "Find actions with app {find:\"…\"}.",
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
            let (face, readingSources) = try await HomeFace.door(dataRoot: dataRoot)
            sharedFace = face
            if let steering = workspace.turn?.peerSteering {
                for source in Set(face.sections.flatMap(\.allRows).flatMap { readingSources[$0.id] ?? [] }).sorted() {
                    steering.mark(dataRoot: dataRoot, peer: source)
                }
            }
            var visible = face.sections.filter { $0.id != "changed" }
            tableReadings = await NativeAgentEngine.forRoot(dataRoot).tableTextReadings(
                for: PartFace(sections: visible), includeStandingTable: false)
            let seen = lastSeen(dataRoot)
            let presence = PersonPresence.read(dataRoot: dataRoot, now: now)
            let browser = BrowserConnectionMirror.home
            let page = ChromePageMirror.page(tab: nil, dataRoot: dataRoot, session: scope)
            var marks = try worldMarks(workspace: workspace, world, dataRoot: dataRoot, person: person, now: now)
            try preserveUnreadMarks(&marks, seen: seen, world: world, workspace: workspace, dataRoot: dataRoot)
            var shown: [String: Mark] = [:]
            if let transition = presence.transition {
                let word = transition.here ? " here" : " away"
                shown["home:presence"] = Mark(fp: word, line: person + word, at: now.timeIntervalSince1970, what: transition.here ? "here" : "away")
            }
            if let browser {
                shown["home:browser"] = Mark(fp: browser, line: "browser: " + browser, at: now.timeIntervalSince1970, what: "changed")
            } else { marks["home:browser"] = seen?.marks["home:browser"] }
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

            let book = try withNames(workspace: workspace, dataRoot) { $0 }
            let told = tell(changed, limit: 5, width: 70, book: book)
            let showsChanged = layout.contentNames("home", profile: SurfaceLayoutStore.profile).contains("changed")
            var acknowledged: Set<String> = presence.transition == nil ? [] : ["home:presence"]
            if showsChanged { acknowledged.formUnion(told.names) }
            var same: String?
            if markSeen, changed.isEmpty {
                let outside: Set<String> = ["people", "helpers", "senses", "elsewhere", "places", "mac"]
                let sections = visible.filter { outside.contains($0.id) }
                if !sections.contains(where: { $0.rows.contains { $0.tone == .failed || $0.tone == .attention } }),
                   let whole = AgentMemo.shared.shownHome(dataRoot.standardizedFileURL.path + "\u{0}" + scope,
                       rows: PartFace(sections: sections).text(tableReadings: tableReadings), now: now.timeIntervalSince1970, within: 120) {
                    visible.removeAll { outside.contains($0.id) }
                    same = "SAME · people, helpers, places and Mac as on the home you saw " + age(now.timeIntervalSince1970 - whole) + " ago"
                }
            }
            let drawn = PartFace(sections: visible)
            var lines = drawn.tableBoundaries(tableReadings) + [agent.uppercased() + " · Snapshot as of " + now.formatted(.iso8601)]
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
                let rows = visibleWork(working, in: body, world: world, audience: audience)
                workspace.turn?[WorkDelivery.self]?.offer(rows)
            }
            if let same { lines.append(same) }
            lines.append(freshness(world))
            if let failure = layout.failure { lines.append(failure.localizedDescription) }
            lines.append(person + ": " + presence.line)
            if let mode = UserDefaults.standard.string(forKey: "nativeagent.viewMode") {
                lines.append(mode.capitalized + " view")
            }
            if let tabs = try homeBrowser(browserPages, workspace: workspace, dataRoot: dataRoot, scope: scope, now: now) {
                lines.append("This chat's browser · " + tabs)
            }
            do {
                let room = try await BodyField.require(workspace.bodyField).macRoom(dataRoot)
                lines.append((["This Mac"] + macFront(person, room: room, now: now)
                    + ["app {page:\"home\", item:\"mac\"}"]).joined(separator: " · "))
            } catch { lines.append("This Mac · " + nameFailure(error)) }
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
                for place in ["browser", "calendar", "reminders"] where places.contains(place) {
                    acknowledged.insert("home:" + place)
                }
                if places.contains("browser"), let page { acknowledged.insert(ownTabs + "tab:" + String(page.tab)) }
            }
            let text = lines.joined(separator: "\n")
            if markSeen, seen.map({ $0.form == Seen.form }) ?? true || world.pending.isEmpty && world.unread.isEmpty {
                var read = world
                read.pending = []
                let drawn = try worldMarks(workspace: workspace, read, dataRoot: dataRoot, person: person, now: now, currentOnly: true)
                    .merging(shown) { a, _ in a }
                Self.markSeen(dataRoot, marks: marks, only: printed(acknowledged.filter { drawn[$0] != nil || marks[$0] == nil },
                                                                    in: text), now: now)
            }
            return text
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

    private static func visibleWork(_ working: PartFace.Section, in body: String, world: AgentWorld, audience: WorkAudience) -> [WorkRow] {
        let bodyLines = body.split(separator: "\n")
        return working.rows.compactMap { row -> WorkRow? in
            guard let job = world.work.first(where: { "job:" + $0.id == row.id && $0.working }),
                  row.title == job.title, row.value == job.status,
                  let line = bodyLines.first(where: {
                      ($0.contains("(row " + row.id + ")") || $0.contains("(row " + row.id + ","))
                          && $0.contains(job.title) && $0.contains(job.status)
                  }) else { return nil }
            return WorkRow(key: audience.prefix + row.id, mark: job.mark, text: String(line))
        }
    }

    private static func homeBrowser(_ browserPages: [AgentWorkspaceLocation], workspace: WorkspaceOperation, dataRoot: URL,
                                    scope: String, now: Date) throws -> String? {
        if let tab = webTabCell(workspace: workspace, dataRoot: dataRoot, scope: scope, now: now) {
            return tab
        } else if !browserPages.isEmpty {
            let open = Set(browserPages.compactMap(AgentWorkspaceNavigation.placeIdentity))
            let tabs = try withNames(workspace: workspace, dataRoot) { book in
                try browserPages.prefix(3).compactMap { page -> String? in
                    guard let id = AgentWorkspaceNavigation.placeIdentity(page) else { return nil }
                    return "browser.tab\(try book.number("browser.tab", id: id, existing: { open })) \"\(clip(page.title, 24))\""
                }
            }
            return tabs.joined(separator: ", ")
        }
        return nil
    }

    static func section(_ label: String, _ rows: [String]) -> [String] {
        let width = max(10, label.count + 1)
        return rows.enumerated().map { ($0.offset == 0 ? pad(label, width) : String(repeating: " ", count: width)) + $0.element }
    }


    struct DeskSplit { var active: [DeskItem] = []; var parked: [DeskItem] = []; var quietDays: Int? }

    static func deskSplit(
        _ state: DeskState,
        boardItems: [DeskItem]? = nil,
        plan: DeskSequencing.Plan? = nil,
        waiting: Set<String>,
        live: Set<String>,
        now: Date
    ) -> DeskSplit {
        let plan = plan ?? DeskSequencing.compute(state, now: now)
        let open = (boardItems ?? state.board.items).filter { $0.parent == nil && !$0.status.isTerminal }.sorted { $0.updatedAt > $1.updatedAt }
        var split = DeskSplit()
        for item in open where !waiting.contains(item.handle) {
            let running = !DeskParking.subtreeHandles(item.handle, in: plan.children).isDisjoint(with: live)
            if DeskParking.parking(item, plan: plan, live: running, now: now).parked { split.parked.append(item) }
            else { split.active.append(item) }
        }
        split.quietDays = split.parked.compactMap { DeskParking.lastTouch($0, in: plan.children) }.max()
            .map { Int(now.timeIntervalSince($0) / 86_400) }
        return split
    }

    static func faultRows(_ faults: [Fault], person: String, now: Date) -> (agent: [String], person: [String]) {
        func rows(forUser: Bool) -> [String] {
            faults.filter { $0.isForUser == forUser }.map { fault in
                let since = fault.since.map { " " + age(now.timeIntervalSince($0)) } ?? ""
                return pad("wrong", 10) + ([failureReason(fault.title) + since, failureReason(fault.words)]
                    + [fault.tap.map { "ask \(person): " + failureReason($0) }, fault.callWords.map(failureReason)].compactMap { $0 }).joined(separator: " · ")
            }
        }
        let agentRows = rows(forUser: false), personRows = rows(forUser: true)
        let cap = 4
        return (Array(agentRows.prefix(cap)) + (agentRows.count > cap ? ["+\(agentRows.count - cap) more wrong"] : []),
                Array(personRows.prefix(cap)) + (personRows.count > cap ? ["+\(personRows.count - cap) more for \(person)"] : []))
    }
}
