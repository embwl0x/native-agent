import Foundation
import SenseCore
import NativeAgentCore
import MindCore
import DeskCore
import PersistenceCore
import NativeAgentShared
import Synchronization
// Blueprint: | `AgentScreen+WorldChanges.swift` | Mark, compare and acknowledge seen world evidence |

extension AgentScreen {

    /// Compare each stable name's fingerprint to distinguish changes from first appearance or removal. A fingerprint is made only of
    /// what its line tells, so a source rewritten with nothing new is no change.
    /// `waits` and `what` are read from the world on every look, so the saved record keeps only what a comparison needs.
    struct Mark: Codable, Equatable {
        var fp: String
        var line: String
        var new: String = ""
        var gone: String = ""
        var at: Double
        var waits = false
        var what = ""
        private enum CodingKeys: String, CodingKey { case fp, line, new, gone, at }
    }

    struct Seen: Codable {
        /// The form its fingerprints are made in. A look saved in another form tells nothing; only a whole look replaces it, as a first look.
        static let form = 1
        var at: Double
        var marks: [String: Mark]
        var form: Int? = Seen.form
        var problem: String? = nil
        private enum CodingKeys: String, CodingKey { case at, marks, form }
    }

    /// Build observations independently of the viewer; exclude the active chat only when reading changes.
    static func worldMarks(workspace: WorkspaceOperation, _ world: AgentWorld, dataRoot: URL, person: String, now: Date,
        currentOnly: Bool = false) throws -> [String: Mark] {
        var marks: [String: Mark] = [:]
        func current(_ parts: String...) -> Bool { !currentOnly || parts.allSatisfy { !world.pending.contains($0) && !world.unread.contains($0) } }
        try withNames(workspace: workspace, dataRoot) { book in
            for contact in world.contacts where current("contacts", "people") {
                let slug = book.slug(id: contact.id, name: contact.name)
                let record = latest(contact, records: world.records)
                let message: String? = if case .string(let id)? = record?.readInput?["message_id"] { id } else { nil }
                let answered = message.flatMap { world.answered[$0] }
                let bare = Contact(id: contact.id, name: contact.name, kind: nil)
                let change = state(bare, record: record, chat: nil, answered: world.answered, now: now).change
                let shown = record.map { $0.shownInline == $0.operationID + ":" + $0.phase } ?? false
                let line = shown || change.isEmpty ? "" : slug + " " + change
                let exchange = record?.exchanges?.last { $0.id == record?.operationID }
                let late = record?.exchanges?.filter { $0.id != record?.operationID && $0.reply != nil }.compactMap(\.settledAt).max()
                // My sending is no change; what a contact says back, or what became of my send, needs me.
                marks[slug] = Mark(fp: [record?.operationID ?? "-", change, late.map { String($0.timeIntervalSince1970) } ?? "-"].joined(separator: "|"),
                    line: line, at: ([answered ?? exchange?.settledAt ?? exchange?.sentAt ?? record?.operationStartedAt, late].compactMap { $0 }.max()
                        ?? .distantPast).timeIntervalSince1970,
                    waits: true, what: change)
                for id in Set([contact.id] + contact.agents) {
                    if let health = world.health[id], health.current, record != nil || health.status != "unavailable", current("health") {
                        marks["health:" + id] = Mark(fp: health.problem ?? "",
                            line: health.problem.map { slug + ": " + $0 } ?? "", at: health.checkedAt.timeIntervalSince1970,
                            waits: true, what: health.status)
                    }
                }
                for chat in world.chats where !chat.answered && (chat.who == contact.id || chat.who == contact.name.lowercased()) {
                    guard let heard = chat.heard else { continue }
                    marks["chat:" + chat.id] = Mark(fp: String(heard.timeIntervalSince1970), line: slug + " wrote", at: heard.timeIntervalSince1970,
                        waits: true, what: "wrote")
                }
            }
            for bot in world.bots where current("bots", "running helpers", "people") {
                let slug = book.slug(id: "bot:" + bot.id.uuidString, name: bot.name)
                let entry = world.latest[bot.id], running = world.running.contains(bot.id)
                // A helper that answered my ask, failed, or waits on the user needs me; a run or a stop is counted.
                var what = "", detail = "", waits = false
                if running { what = "running" }
                else if let entry, !world.handed.contains(entry.id.uuidString) {
                    switch entry.runtimeStatus {
                    case .completed:
                        (what, waits, detail) = (entry.asked == true ? "answered" : "ran", entry.asked == true, ": " + clip(entry.headline, 36))
                    case .failed, .interrupted: (what, waits) = ("failed", true)
                    case .stopped: what = "stopped"
                    case .waitingForApproval, .waitingOnPerson: (what, waits) = ("waiting on " + person, true)
                    }
                }
                let line = what.isEmpty ? "" : slug + " " + what + detail
                marks[slug] = Mark(fp: (entry?.id.uuidString ?? "-") + "|" + what, line: line,
                                   at: (running ? now : entry?.runAt ?? .distantPast).timeIntervalSince1970, waits: waits, what: what)
            }
        }
        if let desk = world.desk, current("desk") {
            for item in desk.items where item.parent == nil || OwnerAttentionPolicy.waitsOnOwner(item) {
                let name = "desk." + item.alias
                let waits = OwnerAttentionPolicy.waitsOnOwner(item)
                let label = waits ? "waiting on " + person : item.spokenStatus
                let at = (NativeTimestampFormat.parseISO8601FractionalFirst(item.updatedAt) ?? now).timeIntervalSince1970
                // What I do by my own hand I already know, so it is seen as it is made: my queue steps are filed by me and closed by my own
                // work. A step the user closed from Desk or Home is theirs, and a wait on the user is always told.
                let personClosed = item.summary == DeskQuickAction.deskCloseOutcome
                    || item.summary == HomeFace.queueDoneOutcome
                    || item.summary == HomeFace.queueDropOutcome
                if !waits, item.origin == .agent, item.project == MyQueue.project, !personClosed {
                    marks[name] = Mark(fp: label, line: "", at: at)
                    continue
                }
                marks[name] = Mark(fp: label, line: name + " → " + label, new: name + " new: " + clip(item.title, 36),
                                   gone: name + " closed", at: at, waits: waits, what: label)
            }
        }
        for approval in world.approvals where current("approvals") {
            marks["approval:" + approval.id] = Mark(fp: "pending", line: "",
                new: "approval: " + clip(approval.title, 40),
                at: (NativeTimestampFormat.parseISO8601FractionalFirst(approval.lastRequestedAt ?? approval.createdAt) ?? now).timeIntervalSince1970, waits: true)
        }
        let placeClock = DateFormatter()
        placeClock.locale = Locale(identifier: "en_US_POSIX")
        placeClock.dateFormat = "HH:mm"
        for event in world.phonePlaces where current("phone places") {
            let prefix = "Phone " + event.transition.rawValue + " "
            let when = " (" + placeClock.string(from: event.timestamp) + ", " + age(now.timeIntervalSince(event.timestamp)) + " ago)"
            // Keep the observation time inside the glance's 44-character line budget.
            let place = clip(String(reflecting: event.name), max(1, 44 - prefix.count - when.count))
            marks["phone-place:" + event.id] = Mark(fp: event.id, line: prefix + place + when, at: event.timestamp.timeIntervalSince1970,
                what: event.transition.rawValue)
        }
        return marks
    }

    static func room(_ name: String, book: NameBook) -> String {
        if name.hasPrefix("desk.") { return "desk" }
        if name.hasPrefix("approval:") { return "approvals" }
        if name.hasPrefix("phone-place:") { return "phone" }
        if name.hasPrefix("home:tab:") { return "browser tabs" }
        if name.hasPrefix("home:") { return String(name.dropFirst(5)) }
        if name.hasPrefix("chat:") || name.hasPrefix("health:") { return "people" }
        return book.slugs[name]?.id.hasPrefix("bot:") == true ? "helpers" : "people"
    }

    struct Change {
        var names: Set<String>
        var at: Double
        var line: String
        var waits: Bool
        var what: String
    }

    static func changes(since seen: Seen?, now marks: [String: Mark], excluding scope: String?) -> [Change] {
        guard let seen, seen.problem == nil, seen.form == Seen.form else { return [] }
        var found: [String: Change] = [:]
        func add(_ name: String, _ line: String, _ at: Double, waits: Bool, what: String) {
            guard !line.isEmpty else { return }
            found[line, default: Change(names: [], at: at, line: line, waits: waits, what: what)].names.insert(name)
        }
        let live = scope.map { "chat:" + $0 }
        for (name, mark) in marks where name != live {
            guard let old = seen.marks[name] else {
                add(name, mark.new.isEmpty ? mark.line : mark.new, mark.at, waits: mark.waits, what: mark.new.isEmpty ? mark.what : "new")
                continue
            }
            if old.fp != mark.fp { add(name, mark.line, mark.at, waits: mark.waits, what: mark.what) }
        }
        for (name, old) in seen.marks where marks[name] == nil { add(name, old.gone, seen.at, waits: false, what: "closed") }
        return found.values.sorted { ($0.waits ? 1 : 0, $0.at, $0.line) > ($1.waits ? 1 : 0, $1.at, $1.line) }
    }

    static func tell(_ changed: [Change], limit: Int, width: Int, book: NameBook) -> (lines: [String], names: Set<String>) {
        func roomOf(_ change: Change) -> String? { change.names.min().map { room($0, book: book) } }
        let waiting = changed.filter(\.waits), shown = waiting.prefix(limit)
        var lines = shown.map { clip($0.line, width) }
        var told = Set(shown.flatMap(\.names))
        let more = waiting.dropFirst(limit)
        if !more.isEmpty {
            var places: [String] = []
            for name in more.compactMap(roomOf) where !places.contains(name) { places.append(name) }
            let count = "+\(more.count) more need me", read = count + ": read " + places.joined(separator: ", ")
            lines.append(read.count <= width ? read : count)
        }
        var rooms: [(name: String, changes: [Change])] = []
        for change in changed where !change.waits {
            guard let name = roomOf(change) else { continue }
            if let index = rooms.firstIndex(where: { $0.name == name }) { rooms[index].changes.append(change) }
            else { rooms.append((name, [change])) }
            told.formUnion(change.names)
        }
        for room in rooms {
            if room.changes.count == 1, let only = room.changes.first { lines.append(clip(only.line, width)); continue }
            var counts: [(what: String, count: Int)] = []
            for change in room.changes {
                if let index = counts.firstIndex(where: { $0.what == change.what }) { counts[index].count += 1 }
                else { counts.append((change.what, 1)) }
            }
            // A count is never cut: a room whose counts do not fit is told by its total, and the agent reads the rest in the room.
            let counted = room.name + ": " + counts.map { "\($0.count) \($0.what)" }.joined(separator: ", ")
            var line = counted.count <= width ? counted : room.name + ": \(room.changes.count) changes"
            if let newest = room.changes.first, width - line.count > 24 { line += " · newest: " + clip(newest.line, width - line.count - 11) }
            lines.append(line)
        }
        return (lines, told)
    }

    /// Missing source evidence cannot close Desk work or announce a helper's run as ended.
    static func preserveUnreadMarks(_ marks: inout [String: Mark], seen: Seen?, world: AgentWorld,
                                    workspace: WorkspaceOperation, dataRoot: URL) throws {
        guard !world.unread.isEmpty, let seen else { return }
        let helpers = world.unread.contains("running helpers")
            ? try withNames(workspace: workspace, dataRoot) { book in
                Set(world.bots.map { book.slug(id: "bot:" + $0.id.uuidString, name: $0.name) })
            } : []
        for (name, mark) in seen.marks where helpers.contains(name)
            || marks[name] == nil && world.unread.contains("desk") && name.hasPrefix("desk.") { marks[name] = mark }
    }

    private static func seenURL(_ dataRoot: URL) -> URL { dataRoot.appendingPathComponent("her_screen/last_seen.json") }

    private static func readSeen(_ url: URL) -> Seen? {
        do {
            let seen = try JSONDecoder().decode(Seen.self, from: Data(contentsOf: url))
            let range = Date.distantPast.timeIntervalSince1970...Date.distantFuture.timeIntervalSince1970
            guard range.contains(seen.at), seen.marks.values.allSatisfy({ range.contains($0.at) }) else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: url.path])
            }
            return seen
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        catch {
            return Seen(at: 0, marks: [:], problem: "Last look unavailable: " + error.localizedDescription
                + ". Saved last_seen.json is preserved; repair it before acknowledging observations.")
        }
    }

    static func lastSeen(_ dataRoot: URL) async -> Seen? {
        let url = seenURL(dataRoot)
        return await AgentMemo.shared.value(dataRoot.standardizedFileURL.path + "\u{0}seen", stamp: [stamp(url)]) { readSeen(url) }
    }

    /// What the agent changes on its Desk by its own hand it already knows: the item is recorded as seen in the state it now has, and the
    /// time of the last look stays where it was, so Home does not tell the change back as news. A wait on the user is still told, and
    /// a step under another item was never told by itself.
    package static func sawOwnDeskChange(_ handle: String, dataRoot: URL) async {
        guard let seen = readSeen(seenURL(dataRoot)), seen.problem == nil, seen.form == Seen.form,
              let item = try? await SwiftNativeDeskStore(dataRoot: dataRoot).liveState().items.first(where: { $0.handle == handle }),
              item.parent == nil, !OwnerAttentionPolicy.waitsOnOwner(item) else { return }
        let name = "desk." + item.alias
        markSeen(dataRoot, marks: [name: Mark(fp: item.spokenStatus, line: "", at: seen.at)], only: [name],
                 now: Date(timeIntervalSince1970: seen.at))
    }

    /// A look merges only identities represented in its output, retaining hidden and capped records at their previous observation. One writer at a time: read,
    /// merge and write happen under one lock. A look over a record saved in another fingerprint form saves all it read, as a first look.
    static func markSeen(_ dataRoot: URL, marks: [String: Mark], only names: Set<String>? = nil, now: Date = Date()) {
        let url = seenURL(dataRoot)
        AgentMemo.shared.seenLock.withLock { _ in
            let previous = readSeen(url)
            guard previous?.problem == nil else { return }
            var seen: Seen
            if let names, previous == nil || previous?.form == Seen.form {
                var saved = previous ?? Seen(at: now.timeIntervalSince1970, marks: [:])
                for name in names { saved.marks[name] = marks[name] }
                // The time of the last look never moves back: a write that carries an older reading leaves a newer look standing.
                saved.at = max(saved.at, now.timeIntervalSince1970)
                seen = saved
            } else { seen = Seen(at: now.timeIntervalSince1970, marks: marks) }
            do { try SwiftNativePersistenceCore.writeDataAtomicDurable(JSONEncoder().encode(seen), to: url) }
            catch {
                RepairOwed.owe(dataRoot, id: UUID().uuidString, kind: .run, operation: "home.seen", owner: url.path,
                    words: "Home was shown, but its seen record could not be saved: \(error.localizedDescription). The previous record is preserved.",
                    tap: ToolFailureError.fileRepairInstruction(url,
                        shape: "Preserve the last_seen object and restore write access. Read home after repair; do not repeat any work."))
            }
        }
    }

    static func markRoomSeen(workspace: WorkspaceOperation, _ location: AgentWorkspaceLocation, dataRoot: URL,
                             observation: (world: AgentWorld, at: Date, health: Set<String>)? = nil) async {
        do {
            if observation == nil, case .record("agent_read", let input, _) = location,
               case .string(let agent)? = input["agent"] {
                guard agent.lowercased().hasPrefix("bot:"),
                      UUID(uuidString: String(agent.dropFirst(4))) != nil else { return }
            }
            let now = observation?.at ?? Date()
            let world: AgentWorld
            if let observation { world = observation.world }
            else { world = await readWorld(workspace: workspace, dataRoot, now: now) }
            guard world.failures.isEmpty, readSeen(seenURL(dataRoot)).map({ $0.form == Seen.form }) ?? true else { return }
            let marks = try worldMarks(workspace: workspace, world, dataRoot: dataRoot, person: names(dataRoot).person, now: now, currentOnly: true)
            var names: Set<String> = []
            switch location {
            case .record("agent_read", let input, _):
                guard case .string(let agent)? = input["agent"] else { return }
                let id = agent.lowercased().hasPrefix("bot:") ? "bot:" + String(agent.dropFirst(4)).uppercased() : agent
                if let slug = try withNames(workspace: workspace, dataRoot, { book in book.slugs.first { $0.value.id.caseInsensitiveCompare(
                    id) == .orderedSame }?.key }) {
                    names.insert(slug)
                }
                if let contact = world.contacts.first(where: { $0.id.caseInsensitiveCompare(agent) == .orderedSame }) {
                    names.formUnion(world.chats.filter { $0.who == contact.id || $0.who == contact.name.lowercased() }.map { "chat:" + $0.id })
                }
            case .record("desk_read", let input, _):
                guard case .string(let handle)? = input["handle"],
                      let alias = world.desk?.items.first(where: { $0.handle == handle })?.alias else { return }
                names.insert("desk." + alias)
            case .record("chat_conversations", let input, _):
                guard case .string(let id)? = input["conversation_session_id"] else { return }
                names.insert("chat:" + id)
            case .area("ongoing"): names = Set(marks.keys.filter { $0.hasPrefix("desk.") })
            case .area("helpers"):
                names = try withNames(workspace: workspace, dataRoot) { book in Set(world.bots.map { book.slug(id: "bot:" + $0.id.uuidString,
                    name: $0.name) }) }
            case .people:
                names = try withNames(workspace: workspace, dataRoot) { book in Set(world.contacts.map { book.slug(id: $0.id, name: $0.name) }) }
            default: return
            }
            names.formUnion((observation?.health ?? []).map { "health:" + $0 })
            markSeen(dataRoot, marks: marks, only: names.intersection(marks.keys), now: now)
        } catch { nativeLog("Workspace observation was not acknowledged: %@", nameFailure(error)) }
    }
}
