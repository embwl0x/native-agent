import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
import NativeAgentShared
// Blueprint: | `ToolDispatcher+DeskRead.swift` | Canonical Desk paging with demand-driven text search and peer names |

extension ToolDispatcher {
    func impl_desk_read(input: DeskReadArgs, turn: Turn? = nil, reach: Reach = .mind) async throws -> JSONValue {
        let store = deskStore()
        let desk: DeskCirculation
        do { desk = try await store.readCirculation(at: Date()) }
        catch let error as DeskError where error.closesDesk {
            throw ToolFailureError(error.localizedDescription, effects: .none, owner: "Desk", code: "desk_unavailable")
        }
        let state = desk.state
        let day = try Self.deskReadWindow(input, reach: reach)
        let handle = input.handle.trimmedNonEmpty
        let query = input.query.trimmedNonEmpty
        func matchesDate(_ stamp: String) -> Bool {
            guard let day else { return true }
            guard let date = DeskClock.parseISO(stamp) else { return false }
            return date >= day.start && date < day.end
        }
        guard handle?.isEmpty != false || query?.isEmpty != false else {
            throw ToolFailureError("Use handle for one exact item or query for text search, not both.", argumentPath: "$.query", effects: .none,
                code: "invalid_input")
        }

        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let locale = Locale(identifier: "en_US_POSIX")
        let needle = query?.folding(options: options, locale: locale) ?? ""
        let queueList = needle == MyQueue.project
        if let extra = input.whatIf {
            guard queueList else { throw deskInvalid("what_if", reason: "Try extra needs on queue.list.") }
            guard extra == .array([]) || DeskRoom.Declaration(extra) != nil else {
                throw ToolFailureError("Use [] for the current fit or give " + DeskRoom.form(for: "what_if"),
                    argumentPath: "$.what_if", effects: .none, code: "invalid_input", status: .refused)
            }
        }
        func matchesText(_ values: @autoclosure () -> [String]) -> Bool {
            needle.isEmpty || values().contains { $0.folding(options: options, locale: locale).contains(needle) }
        }
        let includeArchived = (input.includeArchived ?? false)
        let waitingOnUser = input.waitingOnUser == true
        let onUser = waitingOnUser ? await WaitingList.at(dataRoot).refresh() : .init()
        let waitingHandles = onUser.face.records
        var ownerUnknown = false
        func matchesUserWait(_ item: DeskItem) -> Bool {
            let waits = OwnerAttentionPolicy.waitsOnOwner(item, dataRoot: dataRoot)
            if waits == nil { ownerUnknown = true }
            return waitingHandles.contains(item.handle)
        }
        var exact = try handle.map { try state.matching($0) } ?? []
        let bareID = handle.flatMap { UUID(uuidString: $0) }.map(DeskClock.handle)
        var noteHits: [String: DeskEntry.Excerpt] = [:]
        let rawMatches: [DeskItem]?
        if let handle {
            if exact.isEmpty, !includeArchived {
                if let answer = try await deskInboxCard(handle, turn: turn) { return answer }
            }
            if exact.isEmpty, let bareID { exact = state.items.filter { $0.handle == bareID } }
            if exact.isEmpty, !includeArchived {
                throw ToolFailureError("No live item has handle '\(handle)'; desk.read lists the current handles.", argumentPath: "$.handle",
                    effects: .none, code: "invalid_input")
            }
            rawMatches = exact.filter { matchesDate($0.updatedAt) }
        } else if query?.isEmpty == false || day != nil || waitingOnUser {
            rawMatches = state.items.filter { item in
                guard matchesDate(item.updatedAt) else { return false }
                if queueList {
                    return MyQueue.entry(item) != nil && (!waitingOnUser || matchesUserWait(item))
                }
                let direct = matchesText([item.alias, item.handle, item.project, item.title, item.summary ?? ""]
                    + (item.step.map { [$0.words, $0.source ?? ""] } ?? []))
                if !direct, let query {
                    for note in item.notes.reversed() {
                        guard let range = note.text.range(of: query, options: options, locale: locale) else { continue }
                        noteHits[item.handle] = .init(note, around: range.lowerBound)
                        break
                    }
                    guard noteHits[item.handle] != nil else { return false }
                }
                return !waitingOnUser || matchesUserWait(item)
            }
        } else {
            rawMatches = nil
        }
        var archives: DeskReading.Archives?
        var nextArchiveRead: DoorCall?
        if includeArchived {
            let reference = bareID ?? handle.map(DeskState.reference)
            let reading = await store.archiveReading()
            let archived = reading.rows.enumerated().filter { _, row in
                guard let record = row else { return reference == nil && needle.isEmpty && day == nil }
                guard matchesDate(record.closedAt) else { return false }
                if let reference { return record.handle == reference }
                return matchesText([record.handle, record.project, record.title, record.summary])
            }
            let limit = reach.rows(input.limit, usual: 25, most: 100)
            let offset = input.archivedOffset ?? input.offset ?? 0
            var spent = 0
            let items = try reach.told(archived.dropFirst(offset).prefix(limit), spent: &spent) { entry -> DeskReading.Archived in
                guard let row = entry.element else {
                    return .init(handle: "", title: "I couldn't read archive row \(entry.offset + 1).", project: "",
                                 summary: "", status: "unread", closedAt: "")
                }
                return .init(handle: row.handle, title: row.title, project: row.project, summary: row.summary,
                             status: row.finalStatus.rawValue, closedAt: row.closedAt)
            }
            let end = offset + items.count
            archives = .init(items: items, total: archived.count, count: items.count, limit: reach.isCode ? nil : limit, offset: offset,
                             hasMore: end < archived.count, issue: reading.issue)
            if end < archived.count {
                var args: [String: JSONValue] = ["include_archived": .bool(true), "archived_offset": .int(Int64(end))]
                args["limit"] = reach.isCode ? input.limit.map { .int(Int64($0)) } : .int(Int64(limit))
                if let handle, !handle.isEmpty { args["handle"] = .string(handle) }
                if let query, !query.isEmpty { args["query"] = .string(query) }
                args["updated_on"] = input.updatedOn.map(JSONValue.string)
                args["waiting_on_user"] = input.waitingOnUser.map(JSONValue.bool)
                nextArchiveRead = DoorCall("desk.read", args)
            }
        }
        let partial = archives?.issue != nil
        if let handle, !partial, archives?.total ?? 0 == 0, exact.isEmpty {
            throw deskInvalid("handle", reason: "No item has handle '\(handle)'; desk.read lists the current handles.")
        }
        lazy var peerNames = deskPeerName()
        let page = try Self.workspaceDesk(desk: desk, input: input, handle: handle, query: query,
            queueList: queueList, matches: rawMatches, noteHits: noteHits, dataRoot: dataRoot, reach: reach, peerName: { peerNames($0) })
        let ownerRead = ownerUnknown ? "Some named waits could not be matched because the saved user name was unavailable." : nil
        switch page {
        case .changed(let refusal): return refusal
        case .queue(var list):
            if let extra = input.whatIf {
                guard let turn, let room = await QueueSourceTime.report(turn: turn, root: dataRoot, extra: extra) else {
                    return deskRefusal("I can check what_if against private commitments only on the user's turn in their own conversation.")
                }
                list.room = room
            }
            list.archives = archives
            list.archivesTotal = archives?.total
            list.archivesHasMore = archives?.hasMore
            list.nextArchiveRead = nextArchiveRead
            list.waitingOnUserRead = ownerRead
            return try list.answer(status: partial ? "partial" : "ok")
        case .item(var read), .list(var read, _):
            var found = true
            if case .list(_, let listed) = page { found = listed || archives?.total ?? 0 > 0 }
            if found || partial { read.detail = nil }
            read.archives = archives
            read.archivesTotal = archives?.total
            read.archivesHasMore = archives?.hasMore
            read.nextArchiveRead = nextArchiveRead
            read.waitingOnUserRead = ownerRead
            read.table = .init(ref: MakeStudio.tableRef, title: "The table")
            return try read.answer(status: partial ? "partial" : found ? "ok" : "not_found")
        }
    }

    private static func deskReadWindow(_ input: DeskReadArgs, reach: Reach) throws -> DateInterval? {
        let offsets = [("limit", input.limit), ("offset", input.offset), ("notes_offset", input.notesOffset),
                       ("refs_offset", input.refsOffset), ("detail_offset", input.detailOffset), ("archived_offset", input.archivedOffset)]
        let most = reach.rows(.max, usual: 25, most: 100)
        for (key, supplied) in offsets {
            guard let value = supplied else { continue }
            guard value >= (key == "limit" ? 1 : 0), value <= (key == "limit" ? most : 1_000_000) else {
                throw ToolFailureError("\(key) must be an integer in \(key == "limit" ? "1…\(most)" : "0…1000000").", argumentPath: "$.\(key)",
                    effects: .none, code: "invalid_input")
            }
        }
        let updatedOn = nonblankDoorText(input.updatedOn)
        let now = Date()
        let day: DateInterval?
        if let updatedOn {
            if let window = NativeTimestampFormat.dateWordWindow(updatedOn, now: now) {
                day = window
            } else {
                let formatter = DateFormatter()
                formatter.calendar = Calendar.current
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = .current
                formatter.dateFormat = "yyyy-MM-dd"
                guard let date = formatter.date(from: updatedOn), formatter.string(from: date) == updatedOn else {
                    throw ToolFailureError("updated_on must be a local date word or YYYY-MM-DD.", argumentPath: "$.updated_on",
                        effects: .none, code: "invalid_input")
                }
                day = Calendar.current.dateInterval(of: .day, for: date)
            }
        } else { day = nil }
        return day
    }

    private func deskInboxCard(_ handle: String, turn: Turn?) async throws -> JSONValue? {
        let card: InboxItemRecord?
        do { card = try await ForPerson.at(dataRoot).inboxCard(handle, fromDeskRead: true) }
        catch {
            throw ToolFailureError("The Inbox could not be read: \(error.localizedDescription)", effects: .none,
                                   owner: "inbox", code: "inbox_unreadable")
        }
        if let card {
            await WaitingList.at(dataRoot).current().face.mark([card.id], turn: turn, dataRoot: dataRoot)
            return try DeskReading(card: .init(id: card.id, title: card.title, summary: card.summary, detail: card.detail,
                status: card.status, source: card.source, createdAt: card.created_at, actions: card.actions.map(\.label),
                nextCall: DoorCall(page: "inbox", item: card.id),
                note: "An Inbox card, read whole; its page item carries its buttons.")).answer(status: "ok")
        }
        return nil
    }
}
