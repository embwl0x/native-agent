import SenseCore
import Foundation
@unsafe @preconcurrency import EventKit
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MacNerves
// Blueprint: | `LocalPIMConnectorActions+Reminders.swift` | Reminder CRUD; exact IDs; unknown saves and unavailable callbacks stay explicit |

@MainActor
private final class ReminderReadResult<Value: Sendable> {
    let done = ScopedWaiter()
    var value: Value?
}

extension LocalPIMConnectorActions {
    public static func remindersListDueToday(input: [String: JSONValue], dataRoot: URL, invocation: Parts.Invocation) async throws -> JSONValue {
        let packet: JSONValue = .object(["request": .object(input),
            "now": .string(iso(Date())), "timeZone": .string(TimeZone.current.identifier)])
        switch await Parts(root: dataRoot).call(id: "due-reminders", input: packet, invocation: invocation, as: JSONValue.self) {
        case .success(let value): return NativeAppSecretRedactor.redactValue(value)
        case .failure(let error):
            throw PartCallError(code: NativeAppSecretRedactor.redactText(error.code),
                message: NativeAppSecretRedactor.redactText(error.message))
        }
    }

    static func remindersQueryFlags(input: [String: JSONValue]) throws(CalendarArgumentError) -> (undatedOnly: Bool, includeCompleted: Bool) {
        try (
            inputBool(input, key: "undated_only", defaultValue: false, action: "mac.reminders_query"),
            inputBool(input, key: "include_completed", defaultValue: false, action: "mac.reminders_query")
        )
    }

    public static func remindersQuery(input: [String: JSONValue], handsBack: Bool, reach: Reach = .mind) async throws -> JSONValue {
        let actionId = "mac.reminders_query"
        let flags: (undatedOnly: Bool, includeCompleted: Bool)
        do { flags = try remindersQueryFlags(input: input) }
        catch { return error.result }
        let now = Date()
        let start = parseInputDate(input["due_start"], now: now)
        let end = parseInputDate(input["due_end"], periodEnd: true, now: now)
        let split = parseInputDate(input["split_due_at"], now: now)
        let undatedOnly = flags.undatedOnly
        let sort = input["sort"]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "due"
        guard ["due", "changed"].contains(sort) else {
            return .object(["status": .string("failed"), "actionId": .string(actionId), "effects": .string("none"),
                "reason": .string("sort is due (soonest due first, undated last) or changed (most recently made or edited first).")])
        }
        guard (input["due_start"] == nil || start != nil),
              (input["due_end"] == nil || end != nil),
              (input["split_due_at"] == nil || split != nil),
              !(undatedOnly && (start != nil || end != nil || split != nil)),
              start == nil || end == nil || start! < end! else {
            return .object(["status": .string("failed"), "actionId": .string(actionId), "effects": .string("none"),
                "reason": .string("""
                    Provide valid due_start/due_end/split_due_at with start before end; undated_only cannot be combined with a due range or \
                    split.
                    """)])
        }
        if let refusal = readRefusal(.reminder, actionId: actionId, handsBack: handsBack) { return refusal }
        let store = LocalPIMStore()
        let includeCompleted = flags.includeCompleted
        let query = input["query"]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let listName = input["list_name"]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines)
        let calendars: [EKCalendar]?
        if let listName, !listName.isEmpty {
            calendars = store.calendars(for: .reminder).filter { $0.title.localizedStandardContains(listName) }
        } else { calendars = nil }
        let offset = try ConnectorActions.connectorInputInt(input["offset"], default: 0, min: 0)
        let limit = reach.rows(try input["limit"].map { try ConnectorActions.connectorInputInt($0, default: 20) }, usual: 20, most: 200)
        let response = ReminderReadResult<RemindersAnswer?>()
        let finish: @Sendable (RemindersAnswer?) -> Void = { value in
            Task { @MainActor in response.value = value; response.done.resume() }
        }
        store.fetchReminders(in: calendars, incompleteOnly: false) { reminders in
            guard let reminders else {
                finish(nil)
                return
            }
            typealias Row = (item: EKReminder, due: Time?)
            var matching: [Row] = []
            var completedHidden = 0
            for reminder in reminders {
                if !query.isEmpty && !(reminder.title ?? "").localizedStandardContains(query)
                    && !(reminder.notes ?? "").localizedStandardContains(query) { continue }
                lazy var due = reminderDue(reminder)
                if undatedOnly && due != nil { continue }
                if start != nil || end != nil {
                    guard let date = due?.at else { continue }
                    if let start, date < start { continue }
                    if let end, date >= end { continue }
                }
                if !includeCompleted && reminder.isCompleted { completedHidden += 1; continue }
                matching.append((reminder, due))
            }
            matching.sort {
                if sort == "changed" {
                    let left = $0.item.lastModifiedDate ?? $0.item.creationDate ?? .distantPast
                    let right = $1.item.lastModifiedDate ?? $1.item.creationDate ?? .distantPast
                    return left == right ? $0.item.calendarItemIdentifier < $1.item.calendarItemIdentifier : left > right
                }
                let left = $0.due?.at ?? .distantFuture
                let right = $1.due?.at ?? .distantFuture
                return left == right ? $0.item.calendarItemIdentifier < $1.item.calendarItemIdentifier : left < right
            }
            func page(_ reminders: [Row]) -> RemindersAnswer.Page {
                let rows = reminders.dropFirst(offset).prefix(limit).map { PIMReminder($0.item, due: $0.due, now: now, notesLimit: 300) }
                let next = offset + rows.count
                return .init(reminders: rows, count: rows.count, total: reminders.count, offset: offset, nextOffset: next < reminders.count ? next : nil)
            }
            func part(_ belongs: (Date) -> Bool) -> RemindersAnswer.Page {
                page(matching.filter { ($0.due?.at).map(belongs) ?? false })
            }
            let shown = page(matching)
            finish(RemindersAnswer(reminders: shown.reminders, count: shown.count, total: shown.total, offset: shown.offset, nextOffset: shown.nextOffset,
                before: split.map { split in part { $0 < split } }, onOrAfter: split.map { split in part { $0 >= split } },
                includeCompleted: includeCompleted, completedHidden: completedHidden > 0 ? completedHidden : nil,
                hint: completedHidden > 0 ? "Show completed with include_completed:true." : nil))
        }
        let done = response.done
        await done.park()
        try Task.checkCancellation()
        guard let read = response.value else {
            return .object(["status": .string("failed"), "effects": .string("none"), "actionId": .string(actionId),
                "reason": .string("Reminders supplied no reading before the wait ended. Open Reminders and read again; no empty result was established.")])
        }
        guard let value = read else {
            return .object(["status": .string("failed"), "effects": .string("none"), "actionId": .string(actionId),
                "reason": .string("Reminders read is unavailable.")])
        }
        return try value.answer()
    }

    public static func remindersLists(input: [String: JSONValue], handsBack: Bool) async throws -> JSONValue {
        let actionId = "mac.reminders_lists"
        if let refusal = readRefusal(.reminder, actionId: actionId, handsBack: handsBack) { return refusal }
        let store = LocalPIMStore()
        let lists = store.calendars(for: .reminder)
        let counts = try await readOpenReminders(store: store, calendars: lists) { reminders -> [String: Int] in
            var counts: [String: Int] = [:]
            for reminder in reminders { counts[reminder.calendar.calendarIdentifier, default: 0] += 1 }
            return counts
        }
        guard let open = counts else {
            return .object(["status": .string("failed"), "actionId": .string(actionId), "effects": .string("none"),
                "reason": .string("Reminders read is unavailable. Open Reminders and retry the list read.")])
        }
        return try ReminderListsAnswer(lists: lists.map { PIMReminderList($0, open: open[$0.calendarIdentifier] ?? 0) }, count: lists.count).answer()
    }

    public static func remindersRead(input: [String: JSONValue], handsBack: Bool) async throws -> JSONValue {
        let actionId = "mac.reminders_read"
        let id: String
        do { id = try expectedReminder(input, action: actionId).id }
        catch { return error.result }
        if let refusal = readRefusal(.reminder, actionId: actionId, handsBack: handsBack) { return refusal }
        let store = LocalPIMStore()
        guard let reminder = store.reminder(withIdentifier: id) else {
            let hint = id.count < 30
                ? " Ids are the full identifier a query, read or create returned (36 characters or more); a shortened one never matches." : ""
            return .object(["status": .string("failed"), "actionId": .string(actionId), "effects": .string("none"),
                            "reason": .string("The exact reminder was not found." + hint)])
        }
        return try PIMReminder(reminder).answer()
    }

    struct ReminderUpdateArguments {
        let reminder: ExpectedReminder
        var title: String?
        var notes: String?
        var due: DateComponents?
        var changesDue = false
    }

    static func reminderUpdateArguments(input: [String: JSONValue]) throws(CalendarArgumentError) -> ReminderUpdateArguments {
        func invalid(_ reason: String) -> CalendarArgumentError { .init(action: "mac.reminders_update", reason: reason) }
        var arguments = ReminderUpdateArguments(reminder: try expectedReminder(input, action: "mac.reminders_update"))
        var cleared: Set<String> = []
        if let raw = input["clear_fields"] {
            guard case .array(let fields) = raw else { throw invalid("clear_fields must be an array containing only notes or due_date.") }
            for field in fields {
                guard case .string(let name) = field, ["notes", "due_date"].contains(name) else {
                    throw invalid("clear_fields must be an array containing only notes or due_date.")
                }
                cleared.insert(name)
            }
        }
        if let raw = input["title"] {
            guard case .string(let title) = raw, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw invalid("title must be a nonempty string.")
            }
            arguments.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let raw = input["notes"] {
            guard case .string(let notes) = raw else { throw invalid("notes must be a string; use clear_fields to remove them.") }
            guard !cleared.contains("notes") || notes.isEmpty else { throw invalid("Do not both set and clear notes.") }
            arguments.notes = notes
        }
        if cleared.contains("notes") { arguments.notes = "" }
        if let raw = input["due_date"] {
            arguments.changesDue = true
            if raw != .string("") || !cleared.contains("due_date") {
                guard !cleared.contains("due_date") else { throw invalid("Do not both set and clear due_date.") }
                guard let due = inputTime(raw) else { throw invalid("due_date must be an ISO-8601 date or epoch seconds; use clear_fields to remove it.") }
                arguments.due = due.components
            }
        }
        if cleared.contains("due_date") { arguments.changesDue = true }
        guard arguments.title != nil || arguments.notes != nil || arguments.changesDue else {
            throw invalid("Provide at least one of: title, notes, due_date, clear_fields.")
        }
        return arguments
    }

    public static func remindersUpdate(input: [String: JSONValue], handsBack: Bool, turn: Turn? = nil) async throws -> JSONValue {
        let actionId = "mac.reminders_update"
        let arguments: ReminderUpdateArguments
        do { arguments = try reminderUpdateArguments(input: input) }
        catch { return error.result }
        if let refusal = readRefusal(.reminder, actionId: actionId, handsBack: handsBack) { return refusal }
        let store = LocalPIMStore()
        guard let reminder = store.reminder(withIdentifier: arguments.reminder.id) else {
            return .object(["status": .string(
                "failed"), "effects": .string("none"), "actionId": .string(actionId), "reason": .string("The exact reminder was not found.")])
        }
        guard reminder.calendar.allowsContentModifications else {
            return .object(["status": .string(
                "failed"), "effects": .string("none"), "actionId": .string(actionId), "reason": .string("The reminder list is read-only.")])
        }
        guard arguments.reminder.title == nil || arguments.reminder.title == PIMReminder.title(reminder) else {
            return reminderChanged(actionId)
        }
        if let title = arguments.title { reminder.title = title }
        if let notes = arguments.notes { reminder.notes = notes }
        if arguments.changesDue {
            reminder.dueDateComponents = arguments.due
        }
        try Task.checkCancellation()
        do { try store.save(reminder, consequences: turn?[ActConsequences.self]) }
        catch is CancellationError { throw CancellationError() }
        catch {
            return .object(["status": .string("failed"), "actionId": .string(actionId), "reason": .string(error.localizedDescription)])
        }
        return try PIMReminder(reminder).answer()
    }

    private static func reminderChanged(_ actionId: String) -> JSONValue {
        CalendarArgumentError(action: actionId, reason: "reminder_changed: its title is not the one you saw; read it again before retrying").result
    }

    public static func remindersListRename(input: [String: JSONValue], handsBack: Bool) async throws -> JSONValue {
        try await remindersListWrite(input: input, rename: true, handsBack: handsBack)
    }

    public static func remindersListCreate(input: [String: JSONValue], handsBack: Bool) async throws -> JSONValue {
        try await remindersListWrite(input: input, rename: false, handsBack: handsBack)
    }

    public static func remindersListWrite(input: [String: JSONValue], rename: Bool, handsBack: Bool) async throws -> JSONValue {
        let actionId = rename ? "reminders.list_rename" : "reminders.list_create"
        func failed(_ reason: String) -> JSONValue {
            .object(["status": .string("failed"), "actionId": .string(actionId), "effects": .string("none"), "reason": .string(reason)])
        }
        guard let name = (input[rename ? "new_name" : "name"])?.scalarText?
            .trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return failed("A nonempty list name is required.")
        }
        let requested = input["list"]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines)
        if rename, (requested ?? "").isEmpty { return failed("The exact existing list name is required.") }
        if let refusal = readRefusal(.reminder, actionId: actionId, handsBack: handsBack) { return refusal }
        let store = LocalPIMStore()
        let lists = store.calendars(for: .reminder)
        func sameName(_ title: String, _ name: String) -> Bool {
            title.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
                == name.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        }
        let list: EKCalendar
        if rename, let requested {
            let matches = lists.filter { $0.calendarIdentifier == requested || sameName($0.title, requested) }
            guard matches.count == 1, let match = matches.first else {
                return failed(matches.isEmpty ? "No reminder list has that exact name or id. Lists: " + lists.map(\.title).joined(separator: ", ") + "."
                    : "Multiple reminder lists have that name. Give the intended list a unique name before retrying.")
            }
            guard match.allowsContentModifications else { return failed("The reminder list is read-only.") }
            list = match
        } else {
            guard let defaultList = store.defaultCalendarForNewReminders() else {
                return failed("No default Reminders list is available to choose an account.")
            }
            guard defaultList.allowsContentModifications else { return failed("The default reminder list is read-only.") }
            list = store.makeReminderCalendar(in: defaultList)
        }
        guard !lists.contains(where: { sameName($0.title, name) && $0.calendarIdentifier != list.calendarIdentifier }) else {
            return failed("A reminder list already has that name. Choose a unique name.")
        }
        let previousName = rename ? list.title : nil
        list.title = name
        try Task.checkCancellation()
        do { try store.save(list) }
        catch is CancellationError { throw CancellationError() }
        catch {
            var result: [String: JSONValue] = ["status": .string("failed"), "actionId": .string(actionId),
                "effects": .string("unknown"), "source": .string("eventkit"),
                "list_id": .string(list.calendarIdentifier), "name": .string(name),
                "reason": .string(error.localizedDescription),
                "remedy": .string("Read reminder lists and reconcile this list_id before repeating the write; the save may have taken effect.")]
            if let previousName { result["previous_name"] = .string(previousName) }
            return .object(result)
        }
        guard let saved = store.calendars(for: .reminder).first(where: { $0.calendarIdentifier == list.calendarIdentifier }),
              saved.title == name else {
            return .object(["status": .string("unverified"), "actionId": .string(actionId),
                "list_id": .string(list.calendarIdentifier), "name": .string(name),
                "reason": .string("EventKit accepted the write, but the saved list could not be read back. Verify before claiming success.")])
        }
        return try PIMReminderList(saved).answer()
    }

    public static func remindersCreate(input: [String: JSONValue], handsBack: Bool, turn: Turn? = nil) async throws -> JSONValue {
        if let refusal = readRefusal(.reminder, actionId: "mac.reminders_create", handsBack: handsBack) { return refusal }
        let store = LocalPIMStore()

        guard let title = input["title"]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else {
            return .object([
                "status": .string("failed"),
                "actionId": .string("mac.reminders_create"),
                "effects": .string("none"),
                "reason": .string("Missing required field: title"),
            ])
        }
        let notes = input["notes"]?.scalarText
        let dueDateField = input["due_date"]
        let dueDate = inputTime(dueDateField)
        guard dueDateField == nil || dueDate != nil else {
            return .object([
                "status": .string("failed"),
                "actionId": .string("mac.reminders_create"),
                "effects": .string("none"),
                "reason": .string("due_date could not be parsed. Supply a valid date or omit due_date for an undated reminder."),
            ])
        }
        let listNameField = input["list_name"]
        let listName = listNameField?.scalarText?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let listNameSupplied: Bool = {
            guard let listNameField else { return false }
            if case .null = listNameField { return false }
            return true
        }()
        if listNameSupplied, (listName ?? "").isEmpty {
            return .object([
                "status": .string("failed"),
                "effects": .string("none"),
                "actionId": .string("mac.reminders_create"),
                "reason": .string(
                    "list_name was supplied but names no reminder list. Omit list_name to use "
                    + "the default list, or pass the name of a real one."
                ),
            ])
        }

        let pickedList: EKCalendar?
        if let listName, !listName.isEmpty {
            let lists = store.calendars(for: .reminder)
            let matches = lists.filter { $0.calendarIdentifier == listName || $0.title.lowercased() == listName.lowercased() }
            guard let matched = matches.first else {
                return .object([
                    "status": .string("failed"),
                    "effects": .string("none"),
                    "actionId": .string("mac.reminders_create"),
                    "reason": .string("No reminder list named '\(listName)'"),
                    "available": .array(lists.map { .string($0.title) }),
                ])
            }
            guard matches.count == 1 else {
                return .object([
                    "status": .string("failed"),
                    "effects": .string("none"),
                    "actionId": .string("mac.reminders_create"),
                    "reason": .string("Multiple reminder lists are named '\(listName)'. Give the intended list a unique name before retrying."),
                ])
            }
            pickedList = matched
        } else {
            pickedList = store.defaultCalendarForNewReminders()
        }
        guard let targetList = pickedList else {
            return .object([
                "status": .string("failed"),
                "effects": .string("none"),
                "actionId": .string("mac.reminders_create"),
                "reason": .string("No reminder list available to write to"),
            ])
        }

        let reminder = store.makeReminder()
        reminder.title = title
        if let notes, !notes.isEmpty { reminder.notes = notes }
        if let dueDate {
            reminder.dueDateComponents = dueDate.components
        }
        reminder.calendar = targetList

        do {
            try store.save(reminder, consequences: turn?[ActConsequences.self])
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .object([
                "status": .string("failed"),
                "effects": .string("unknown"),
                "actionId": .string("mac.reminders_create"),
                "reason": .string(error.localizedDescription),
            ])
        }

        return try PIMReminder(reminder).answer()
    }

    nonisolated static func reminderDue(_ reminder: EKReminder) -> Time? {
        guard var parts = reminder.dueDateComponents, let year = parts.year, year > 0, parts.month != nil, parts.day != nil else { return nil }
        let allDay = parts.hour == nil
        var calendar = parts.calendar ?? Calendar(identifier: .gregorian)
        if allDay { parts.timeZone = .current }
        if let zone = parts.timeZone { calendar.timeZone = zone }
        parts.calendar = calendar
        guard parts.isValidDate(in: calendar), let at = parts.date else { return nil }
        return Time(at: at, allDay: allDay)
    }

    public static func remindersComplete(input: [String: JSONValue], handsBack: Bool, turn: Turn? = nil) async throws -> JSONValue {
        if let refusal = readRefusal(.reminder, actionId: "mac.reminders_complete", handsBack: handsBack) { return refusal }
        let store = LocalPIMStore()

        let id = ThingArgument.id(input["id"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = input["title"]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        func failed(_ reason: String) -> JSONValue {
            .object(["status": .string("failed"), "actionId": .string("mac.reminders_complete"), "effects": .string("none"), "reason": .string(reason)])
        }
        if input["id"] != nil, id.isEmpty { return failed("The supplied reminder id is empty or invalid. Refresh the reminder and use its exact id.") }
        guard !id.isEmpty || !title.isEmpty else {
            return failed("Give the reminder's title (or its id from mac_reminders_list_due_today).")
        }
        var found = id.isEmpty ? nil : store.reminder(withIdentifier: id)
        if id.isEmpty {
            let wanted = title.lowercased()
            let open = try await openReminders(store: store) { reminders in
                reminders.map { (id: $0.calendarItemIdentifier, title: $0.title ?? "") }
            }
            let exact = open.filter { $0.title.lowercased() == wanted }
            guard exact.count == 1 else {
                let near = exact.isEmpty ? open.filter { $0.title.lowercased().contains(wanted) } : exact
                let names = near.prefix(5).map { "\"\($0.title)\"" }.joined(separator: ", ")
                return failed(exact.count > 1
                    ? "\(exact.count) open reminders are titled \"\(title.isEmpty ? id : title)\"; give the id from mac_reminders_list_due_today."
                    : "No open reminder is titled exactly \"\(title.isEmpty ? id : title)\"." + (
                        near.isEmpty ? "" : " Close: \(names). Give one of those exactly."))
            }
            found = store.reminder(withIdentifier: exact[0].id)
        }
        guard let reminder = found else { return failed(
            "That exact reminder could not be resolved. Read reminders again and use its current id; no reminder was completed.") }
        if let seen = ThingArgument.saw("title", in: input["id"]), seen != PIMReminder.title(reminder) { return reminderChanged("mac.reminders_complete") }

        let completedAt = Date()
        reminder.isCompleted = true
        reminder.completionDate = completedAt

        do {
            try store.save(reminder, consequences: turn?[ActConsequences.self])
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .object([
                "status": .string("failed"),
                "effects": .string("unknown"),
                "actionId": .string("mac.reminders_complete"),
                "reason": .string(error.localizedDescription),
            ])
        }

        return try PIMReminder(reminder).answer()
    }

    public static func remindersDelete(input: [String: JSONValue], handsBack: Bool, turn: Turn? = nil) async throws -> JSONValue {
        let actionId = "mac.reminders_delete"
        func failed(_ reason: String, effects: String = "none") -> JSONValue {
            .object(["status": .string("failed"), "actionId": .string(actionId), "effects": .string(effects), "reason": .string(reason)])
        }
        let expected: ExpectedReminder
        do { expected = try expectedReminder(input, action: actionId) }
        catch { return error.result }
        if let refusal = readRefusal(.reminder, actionId: actionId, handsBack: handsBack) { return refusal }
        let store = LocalPIMStore()
        guard let reminder = store.reminder(withIdentifier: expected.id) else { return failed("reminder_not_found") }
        guard expected.title == nil || expected.title == PIMReminder.title(reminder) else { return reminderChanged(actionId) }
        guard reminder.calendar.allowsContentModifications else { return failed("reminder_list_read_only") }
        do { try store.remove(reminder, consequences: turn?[ActConsequences.self]) }
        catch is CancellationError { throw CancellationError() }
        catch { return failed(error.localizedDescription, effects: "unknown") }
        return try ReceiptAnswer().answer()
    }

    static func openReminders<Value: Sendable>(store: LocalPIMStore, read: @escaping @Sendable ([EKReminder]) -> Value) async throws -> Value {
        guard let value = try await readOpenReminders(store: store, calendars: nil, read: read) else {
            throw NSError(domain: "NativeAgentReminders", code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Reminders read is unavailable. Open Reminders and read again."])
        }
        return value
    }

    private static func readOpenReminders<Value: Sendable>(store: LocalPIMStore, calendars: [EKCalendar]?,
        read: @escaping @Sendable ([EKReminder]) -> Value) async throws -> Value? {
        let response = ReminderReadResult<Value>()
        store.fetchReminders(in: calendars, incompleteOnly: true) { reminders in
            guard let reminders else {
                Task { @MainActor in response.done.resume() }
                return
            }
            let value = read(reminders)
            Task { @MainActor in response.value = value; response.done.resume() }
        }
        let done = response.done
        await done.park()
        try Task.checkCancellation()
        return response.value
    }
}
