import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
import NativeAgentShared
// Blueprint: | `ToolDispatcher+DeskRead.swift` | Canonical Desk paging |

extension ToolDispatcher {
    func impl_desk_read(input: DeskReadArgs) async throws -> JSONValue {
        let store = deskStore()
        let state: DeskState
        do { state = try await store.liveState() }
        catch let error as DeskError where error.needsJournalRepair {
            throw ToolFailureError(error.localizedDescription, effects: .none, owner: "Desk",
                nextCall: DeskRepairAction.nextCall, code: "desk_unavailable")
        }
        let offsets = [("limit", input.limit), ("offset", input.offset?.value), ("notes_offset", input.notesOffset?.value),
                       ("refs_offset", input.refsOffset?.value), ("detail_offset", input.detailOffset?.value), ("archived_offset", input.archivedOffset)]
        for (key, supplied) in offsets {
            guard let value = supplied else { continue }
            guard value >= (key == "limit" ? 1 : 0), value <= (key == "limit" ? 100 : 1_000_000) else {
                throw ToolFailureError("\(key) must be an integer in \(key == "limit" ? "1…100" : "0…1000000").", argumentPath: "$.\(key)",
                    effects: .none, code: "invalid_input")
            }
        }
        let handle = input.handle.trimmedNonEmpty
        let query = input.query.trimmedNonEmpty
        let updatedOn = nonblankDoorText(input.updatedOn)
        let now = Date()
        let day: DateInterval?
        if let updatedOn {
            let formatter = DateFormatter()
            formatter.calendar = Calendar.current
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = .current
            formatter.dateFormat = "yyyy-MM-dd"
            if let window = NativeTimestampFormat.dateWordWindow(updatedOn, now: now) {
                day = window
            } else if let date = formatter.date(from: updatedOn), formatter.string(from: date) == updatedOn {
                day = Calendar.current.dateInterval(of: .day, for: date)
            } else {
                throw ToolFailureError("updated_on must be a local date word or YYYY-MM-DD.", argumentPath: "$.updated_on",
                    effects: .none, code: "invalid_input")
            }
        } else { day = nil }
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
        func matchesText(_ values: [String]) -> Bool {
            return needle.isEmpty || values.contains { $0.folding(options: options, locale: locale).contains(needle) }
        }
        let includeArchived = (input.includeArchived ?? false)
        let waitingOnUser = input.waitingOnUser == true
        var ownerUnknown = false
        func matchesUserWait(_ item: DeskItem) -> Bool {
            if let entry = MyQueue.entry(item), entry.step.status != .stopped, !MyQueue.isOver(entry, at: now),
               let condition = MyQueue.when(entry) {
                switch condition {
                case .userWrites, .userHere, .userAway: return true
                default: break
                }
            }
            let waits = OwnerAttentionPolicy.waitsOnOwner(item, dataRoot: dataRoot)
            if waits == nil { ownerUnknown = true }
            return waits == true
        }
        let exact = try handle.map { try state.matching($0) } ?? []
        let rawMatches: [DeskItem]
        if let handle {
            if exact.isEmpty, !includeArchived {
                let card: InboxItemRecord?
                do { card = try await ForPerson.at(dataRoot).inboxCard(handle, fromDeskRead: true) }
                catch {
                    throw ToolFailureError("The Inbox could not be read: \(error.localizedDescription)", effects: .none,
                                           owner: "inbox", code: "inbox_unreadable")
                }
                if let card {
                    var read: [String: JSONValue] = ["status": .string("ok"), "kind": .string("inbox_card"), "id": .string(card.id),
                        "source": .string(card.source), "title": .string(card.title), "summary": .string(card.summary),
                        "created_at": .string(card.created_at), "card_status": .string(card.status),
                        "actions": .array(card.actions.map { .string($0.label) }),
                        "next_call": .object(["tool": .string("app"), "input": .object(["page": .string("inbox"), "item": .string(card.id)])]),
                        "note": .string("An Inbox card, read whole; its page item carries its buttons.")]
                    if let detail = card.detail { read["detail"] = .string(detail) }
                    return .object(read)
                }
                throw ToolFailureError("No live item has handle '\(handle)'; desk.read lists the current handles.", argumentPath: "$.handle",
                    effects: .none, code: "invalid_input")
            }
            rawMatches = exact.filter { matchesDate($0.updatedAt) }
        } else if query?.isEmpty == false || day != nil || waitingOnUser {
            let isQueueList = needle == MyQueue.project
            rawMatches = state.items.filter { item in
                guard matchesDate(item.updatedAt) else { return false }
                let matchesQuery = isQueueList ? MyQueue.entry(item) != nil : matchesText(
                    [item.alias, item.handle, item.project, item.title, item.summary ?? ""]
                    + (item.step.map { [$0.words, $0.source ?? ""] } ?? []))
                return matchesQuery && (!waitingOnUser || matchesUserWait(item))
            }
        } else {
            rawMatches = []
        }
        var archiveProjection = ""
        var archivedMatchCount = 0
        var nextArchiveRead: JSONValue = .null
        var archives: JSONValue = .null
        if includeArchived {
            let archived = try await store.archivedRecords().filter { record in
                guard matchesDate(record.closedAt) else { return false }
                if let handle, !handle.isEmpty { return record.handle == DeskState.reference(handle) }
                return matchesText([record.handle, record.project, record.title, record.summary])
            }
            archivedMatchCount = archived.count
            let limit = input.limit ?? 25
            let offset = input.archivedOffset ?? input.offset?.value ?? 0
            let shown = Array(archived.dropFirst(offset).prefix(limit))
            let archiveText = shown.map {
                "  \($0.handle) \($0.finalStatus.rawValue) \($0.project) · \($0.title) — \($0.summary)"
            }.joined(separator: "\n")
            archiveProjection = "\n\narchived (\(archived.count) matching, offset \(offset)):\n" + archiveText
            archives = .object([
                "items": .array(shown.map { .object([
                    "handle": .string($0.handle), "title": .string($0.title), "project": .string($0.project),
                    "summary": .string($0.summary), "status": .string($0.finalStatus.rawValue), "closed_at": .string($0.closedAt),
                ]) }),
                "total": .int(Int64(archived.count)), "count": .int(Int64(shown.count)),
                "limit": .int(Int64(limit)), "offset": .int(Int64(offset)), "has_more": .bool(offset + shown.count < archived.count),
            ])
            if offset + shown.count < archived.count {
                var args: [String: JSONValue] = ["include_archived": .bool(true), "archived_offset": .int(Int64(offset + shown.count)),
                    "limit": .int(Int64(limit))]
                if let handle, !handle.isEmpty { args["handle"] = .string(handle) }
                if let query, !query.isEmpty { args["query"] = .string(query) }
                args["updated_on"] = input.updatedOn.map(JSONValue.string)
                args["waiting_on_user"] = input.waitingOnUser.map(JSONValue.bool)
                nextArchiveRead = .object(["tool": .string("app"), "input": .object([
                    "action": .string("desk.read"), "args": .object(args)])])
            }
        }
        if let handle, archivedMatchCount == 0, exact.isEmpty {
            throw deskInvalid("handle", reason: "No item has handle '\(handle)'; desk.read lists the current handles.")
        }
        guard case .object(var result) = try Self.workspaceDesk(state: state, input: input, handle: handle, query: query, matches: rawMatches,
                                                               dataRoot: dataRoot, peerName: deskPeerName()) else {
            preconditionFailure("Desk projection must be an object")
        }
        if includeArchived {
            result["archives"] = archives
            result["archived_projection"] = .string(archiveProjection)
            result["archivedMatchCount"] = .int(Int64(archivedMatchCount))
            result["next_archive_read"] = nextArchiveRead
            result["archives_has_more"] = .bool(nextArchiveRead != .null)
            result["archives_total"] = .int(Int64(archivedMatchCount))
            if archivedMatchCount > 0 { result["status"] = .string("ok"); result["detail"] = nil }
        }
        if ownerUnknown {
            result["waiting_on_user_read"] = .object(["status": .string("unknown"),
                "detail": .string("Some named waits could not be matched because the saved user name was unavailable.")])
        }
        result["table"] = .object(["ref": .string(MakeStudio.tableRef), "title": .string("The table"),
            "read": .object(["piece": .string(MakeStudio.tableRef)])])
        return .object(result)
    }
}
