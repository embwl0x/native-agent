import Foundation
import SenseCore
import NativeAgentCore
import MindCore
import DeskCore
import PersistenceCore
import NativeAgentShared
import Synchronization
// Blueprint: | `AgentScreen+WorldChanges.swift` | Mark, compare and acknowledge world evidence, excluding Desk and full Home marks from both sides of the automatic glance |

extension AgentScreen {

    struct Mark: Codable, Equatable, Sendable {
        var fp: String
        var line: String
        var new: String = ""
        var gone: String = ""
        var at: Double
        var waits = false
        var what = ""
        private enum CodingKeys: String, CodingKey { case fp, line, new, gone, at }
    }

    struct Seen: Codable, Sendable {
        static let form = 1
        var at: Double
        var marks: [String: Mark]
        var form: Int? = Seen.form
        var problem: String? = nil
        private enum CodingKeys: String, CodingKey { case at, marks, form }
    }

    static func glanceChanges(workspace: WorkspaceOperation, _ world: AgentWorld, dataRoot: URL, person: String, now: Date,
                              since seen: Seen?, excluding scope: String?) throws -> [Change] {
        var marks = try worldMarks(workspace: workspace, world, dataRoot: dataRoot, person: person, now: now, includeDesk: false)
        try preserveUnreadMarks(&marks, seen: seen, world: world, workspace: workspace, dataRoot: dataRoot, includeDesk: false)
        return changes(since: seen, now: marks, excluding: scope, includeClosures: false)
    }

    static func worldMarks(workspace: WorkspaceOperation, _ world: AgentWorld, dataRoot: URL, person: String, now: Date,
        currentOnly: Bool = false, includeDesk: Bool = true) throws -> [String: Mark] {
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
        if includeDesk, let desk = world.desk, current("desk") {
            for item in desk.items where item.parent == nil || OwnerAttentionPolicy.waitsOnOwner(item) {
                let name = "desk." + item.alias
                let waits = OwnerAttentionPolicy.waitsOnOwner(item)
                let label = waits ? "waiting on " + person : item.spokenStatus
                let at = (NativeTimestampFormat.parseISO8601FractionalFirst(item.updatedAt) ?? now).timeIntervalSince1970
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

    static func changes(since seen: Seen?, now marks: [String: Mark], excluding scope: String?, includeClosures: Bool = true) -> [Change] {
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
        if includeClosures {
            for (name, old) in seen.marks where marks[name] == nil { add(name, old.gone, seen.at, waits: false, what: "closed") }
        }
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
            let counted = room.name + ": " + counts.map { "\($0.count) \($0.what)" }.joined(separator: ", ")
            var line = counted.count <= width ? counted : room.name + ": \(room.changes.count) changes"
            if let newest = room.changes.first, width - line.count > 24 { line += " · newest: " + clip(newest.line, width - line.count - 11) }
            lines.append(line)
        }
        return (lines, told)
    }

    static func preserveUnreadMarks(_ marks: inout [String: Mark], seen: Seen?, world: AgentWorld,
                                    workspace: WorkspaceOperation, dataRoot: URL, includeDesk: Bool = true) throws {
        guard !world.unread.isEmpty, let seen else { return }
        if world.unread.contains("running helpers") {
            let helpers = try withNames(workspace: workspace, dataRoot) { book in
                Set(world.bots.map { book.slug(id: "bot:" + $0.id.uuidString, name: $0.name) })
            }
            for name in helpers {
                if let mark = seen.marks[name] { marks[name] = mark }
            }
        }
        if includeDesk, world.unread.contains("desk") {
            for (name, mark) in seen.marks where name.hasPrefix("desk.") && marks[name] == nil { marks[name] = mark }
        }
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

    package static func sawOwnDeskChange(_ handle: String, dataRoot: URL) async {
        guard let seen = readSeen(seenURL(dataRoot)), seen.problem == nil, seen.form == Seen.form,
              let item = try? await DeskStore(dataRoot: dataRoot).liveState().items.first(where: { $0.handle == handle }),
              item.parent == nil, !OwnerAttentionPolicy.waitsOnOwner(item) else { return }
        let name = "desk." + item.alias
        markSeen(dataRoot, marks: [name: Mark(fp: item.spokenStatus, line: "", at: seen.at)], only: [name],
                 now: Date(timeIntervalSince1970: seen.at))
    }

    static func markSeen(_ dataRoot: URL, marks: [String: Mark], only names: Set<String>? = nil, now: Date = Date()) {
        let url = seenURL(dataRoot)
        AgentMemo.shared.seenLock.withLock { _ in
            let previous = readSeen(url)
            guard previous?.problem == nil else { return }
            let workOnly = names?.isEmpty == false && names?.allSatisfy { $0.hasPrefix("work:") } == true
            if workOnly, let previous, previous.form != Seen.form { return }
            var seen: Seen
            if let names, previous == nil || previous?.form == Seen.form {
                var saved = previous ?? Seen(at: now.timeIntervalSince1970, marks: [:])
                for name in names where (saved.marks[name]?.at ?? -.infinity) <= (marks[name]?.at ?? now.timeIntervalSince1970) {
                    saved.marks[name] = marks[name]
                }
                if !workOnly { saved.at = max(saved.at, now.timeIntervalSince1970) }
                seen = saved
            } else { seen = Seen(at: now.timeIntervalSince1970, marks: marks) }
            do { try DurableFiles.writeDataAtomicDurable(JSONEncoder().encode(seen), to: url) }
            catch {
                RepairOwed.owe(dataRoot, id: UUID().uuidString, kind: .run, operation: "home.seen", owner: url.path,
                    words: "Home was shown, but its seen record could not be saved: \(error.localizedDescription). The previous record is preserved.",
                    tap: ToolFailureError.fileRepairInstruction(url,
                        shape: "Preserve the last_seen object and restore write access. Read home after repair; do not repeat any work."))
            }
        }
    }

    static func printed(_ names: Set<String>, in text: String) -> Set<String> {
        func inside(_ character: Character) -> Bool { character.isLetter || character.isNumber || character == "_" || character == "-" }
        return names.filter { name in
            if name.contains(":") { return true }
            var from = text.startIndex
            while let found = text.range(of: name, range: from..<text.endIndex) {
                let before = found.lowerBound == text.startIndex ? nil : text[text.index(before: found.lowerBound)]
                let after = found.upperBound == text.endIndex ? nil : text[found.upperBound]
                if !(before.map { inside($0) || $0 == "." } ?? false), !(after.map(inside) ?? false) { return true }
                from = found.upperBound
            }
            return false
        }
    }

    static func markRoomSeen(workspace: WorkspaceOperation, _ location: AgentWorkspaceLocation, dataRoot: URL, scope: String, shown: String,
                             observation: (world: AgentWorld, at: Date, health: Set<String>)? = nil) async {
        do {
            if case .area("ongoing") = location { return }
            if WorkAudience(workspace, scope: scope, root: dataRoot).limited { return }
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
            case .area("helpers"):
                names = try withNames(workspace: workspace, dataRoot) { book in Set(world.bots.map { book.slug(id: "bot:" + $0.id.uuidString,
                    name: $0.name) }) }
            case .people:
                names = try withNames(workspace: workspace, dataRoot) { book in Set(world.contacts.map { book.slug(id: $0.id, name: $0.name) }) }
            default: return
            }
            names = printed(names, in: shown)
            names.formUnion((observation?.health ?? []).map { "health:" + $0 })
            markSeen(dataRoot, marks: marks, only: names.intersection(marks.keys), now: now)
        } catch { nativeLog("Workspace observation was not acknowledged: %@", nameFailure(error)) }
    }
}
