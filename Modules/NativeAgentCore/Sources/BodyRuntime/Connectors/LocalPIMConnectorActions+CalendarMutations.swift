import SenseCore
import Foundation
@unsafe @preconcurrency import EventKit
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MacNerves
// Blueprint: | `LocalPIMConnectorActions+CalendarMutations.swift` | Checked EventKit calendar creation, modification and deletion. |

extension LocalPIMConnectorActions {
    public static func calendarCreateEvent(input: [String: JSONValue], handsBack: Bool, turn: Turn? = nil) async throws -> JSONValue {
        let access = currentEventKitAuthorization(for: .event)
        let isWriteOnly = access == .limited
        guard access == .granted || isWriteOnly else {
            return permissionEnvelope(actionId: "mac.calendar_create_event", source: "calendar", authorization: access,
                                      mode: .write, handsBack: handsBack)
        }

        guard let title = input["title"]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else {
            return .object([
                "status": .string("failed"),
                "effects": .string("none"),
                "actionId": .string("mac.calendar_create_event"),
                "reason": .string("Missing required field: title"),
            ])
        }
        let now = Date()
        guard let start = inputTime(input["start"], now: now) else {
            return CalendarArgumentError(action: "mac.calendar_create_event", reason: "Give start as a local day, ISO time or epoch seconds.").result
        }
        let allDay: Bool
        do { allDay = try inputBool(input, key: "all_day", defaultValue: start.allDay, action: "mac.calendar_create_event") }
        catch { return error.result }
        let end = inputTime(input["end"], now: now)
        guard input["end"] == nil || end != nil, !allDay || (start.allDay && end?.allDay != false) else {
            return CalendarArgumentError(action: "mac.calendar_create_event", reason: "Give a valid end. All-day events take local dates.").result
        }
        let startDate = start.at
        let endDate = end?.at ?? (allDay ? Calendar.current.dateInterval(of: .day, for: startDate)?.end : startDate.addingTimeInterval(3600))
        guard let endDate, endDate > startDate else {
            return CalendarArgumentError(action: "mac.calendar_create_event", reason: "Give an exclusive end after start.").result
        }
        let notes = input["notes"]?.scalarText
        let location = input["location"]?.scalarText
        let calendarNameField = input["calendar_name"]
        let calendarName = calendarNameField?.scalarText?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if input["calendar_id"] != nil, ThingArgument.id(input["calendar_id"])?.isEmpty != false {
            return .object(["status": .string("failed"), "effects": .string("none"), "reason": .string("Unknown calendar_id.")])
        }
        let calendarNameSupplied: Bool = {
            guard let calendarNameField else { return false }
            if case .null = calendarNameField { return false }
            return true
        }()
        if calendarNameSupplied, (calendarName ?? "").isEmpty {
            return .object([
                "status": .string("failed"),
                "effects": .string("none"),
                "actionId": .string("mac.calendar_create_event"),
                "reason": .string("Choose an explicit calendar_id or a unique exact calendar_name."),
            ])
        }

        let store = LocalPIMStore()
        let pickedCalendar: EKCalendar?
        if let calendarID = ThingArgument.id(input["calendar_id"]), !calendarID.isEmpty {
            let calendars = isWriteOnly ? store.defaultCalendarForNewEvents.map { [$0] } ?? [] : store.calendars(for: .event)
            guard let matched = calendars.first(where: { $0.calendarIdentifier == calendarID }),
                  calendarName == nil || matched.title.caseInsensitiveCompare(calendarName!) == .orderedSame else {
                return .object(["status": .string(
                    "failed"), "effects": .string("none"), "reason": .string("calendar_id is unavailable or does not match calendar_name.")])
            }
            pickedCalendar = matched
        } else if isWriteOnly {
            if let calendarName, !calendarName.isEmpty {
                return .object([
                    "status": .string("failed"),
                    "effects": .string("none"),
                    "actionId": .string("mac.calendar_create_event"),
                    "reason": .string(
                        "calendar_name '\(calendarName)' cannot be honoured: Calendar access is "
                        + "write-only, so calendars cannot be enumerated. Omit calendar_name to "
                        + "use the default calendar, or grant full Calendar access."
                    ),
                ])
            }
            pickedCalendar = store.defaultCalendarForNewEvents
        } else if let calendarName, !calendarName.isEmpty {
            let calendars = store.calendars(for: .event)
            let matches = calendars.filter { $0.title.caseInsensitiveCompare(calendarName) == .orderedSame }
            guard matches.count == 1, let matched = matches.first else {
                return .object([
                    "status": .string("failed"),
                    "effects": .string("none"),
                    "actionId": .string("mac.calendar_create_event"),
                    "reason": .string("Calendar name is missing or ambiguous; choose an exact calendar_id."),
                    "available": .array(calendars.map { .object(["id": .string($0.calendarIdentifier), "name": .string($0.title)]) }),
                ])
            }
            pickedCalendar = matched
        } else {
            pickedCalendar = store.defaultCalendarForNewEvents
        }
        guard let targetCalendar = pickedCalendar else {
            return .object([
                "status": .string("failed"),
                "effects": .string("none"),
                "actionId": .string("mac.calendar_create_event"),
                "reason": .string("I can’t find a calendar to write to in Apple Calendar. Check the calendar app or site you use."),
            ])
        }

        guard isWriteOnly || targetCalendar.allowsContentModifications else {
            return .object(["status": .string("failed"), "effects": .string("none"), "reason": .string("The selected calendar is read-only.")])
        }

        let event = store.makeEvent()
        event.title = title
        event.isAllDay = allDay
        event.startDate = startDate
        event.endDate = endDate
        if let notes, !notes.isEmpty { event.notes = notes }
        if let location, !location.isEmpty { event.location = location }
        event.calendar = targetCalendar

        do {
            try store.save(event, consequences: turn?[ActConsequences.self])
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .object([
                "status": .string("failed"),
                "actionId": .string("mac.calendar_create_event"),
                "reason": .string(error.localizedDescription),
            ])
        }

        return try PIMEvent(event).answer()
    }

    struct CalendarModifyArguments {
        let event: ExpectedEvent
        var title: String?
        var start: Time?
        var end: Time?
        var notes: String?
        var location: String?
        var fields: [String] = []
    }

    static func calendarModifyArguments(input: [String: JSONValue]) throws(CalendarArgumentError) -> CalendarModifyArguments {
        func invalid(_ reason: String) -> CalendarArgumentError {
            CalendarArgumentError(action: "mac.calendar_modify_event", reason: reason)
        }
        var arguments = CalendarModifyArguments(event: try expectedEvent(input, action: "mac.calendar_modify_event"))
        if input.keys.contains("title") {
            guard case .string(let raw) = input["title"] else {
                throw invalid("Invalid field: title (must be a non-empty string)")
            }
            let title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { throw invalid("Invalid field: title (must be a non-empty string)") }
            arguments.title = title
            arguments.fields.append("title")
        }
        let now = Date()
        if input.keys.contains("start") {
            guard let start = inputTime(input["start"], now: now) else {
                throw invalid("start needs a time like 2026-09-25T15:00 (local), one with Z or an offset, or epoch seconds.")
            }
            arguments.start = start
            arguments.fields.append("start")
        }
        if input.keys.contains("end") {
            guard let end = inputTime(input["end"], now: now) else {
                throw invalid("end needs a time like 2026-09-25T16:00 (local), one with Z or an offset, or epoch seconds.")
            }
            arguments.end = end
            arguments.fields.append("end")
        }
        if input.keys.contains("notes") {
            guard case .string(let notes) = input["notes"] else {
                throw invalid("Invalid field: notes (must be a string; use an empty string to clear it)")
            }
            arguments.notes = notes
            arguments.fields.append("notes")
        }
        if input.keys.contains("location") {
            guard case .string(let location) = input["location"] else {
                throw invalid("Invalid field: location (must be a string; use an empty string to clear it)")
            }
            arguments.location = location
            arguments.fields.append("location")
        }
        guard !arguments.fields.isEmpty else {
            throw invalid("Provide at least one of: title, start, end, notes, location")
        }
        return arguments
    }

    public static func calendarModifyEvent(input: [String: JSONValue], handsBack: Bool, turn: Turn? = nil) async throws -> JSONValue {
        let arguments: CalendarModifyArguments
        do { arguments = try calendarModifyArguments(input: input) }
        catch { return error.result }
        if let refusal = readRefusal(.event, actionId: "mac.calendar_modify_event", handsBack: handsBack) { return refusal }
        guard let match = try await LocalPIMStore.occurrence(id: arguments.event.id, expectedStart: arguments.event.start) else {
            return .object([
                "status": .string("failed"),
                "effects": .string("none"),
                "actionId": .string("mac.calendar_modify_event"),
                "reason": .string("event_not_found"),
                "detail": .string("No calendar event has that id, so nothing changed. List the calendar for current ids."),
            ])
        }
        guard let event = match.event else {
            return occurrenceNeeded("mac.calendar_modify_event", arguments.event)
        }
        let store = LocalPIMStore(match.store)
        guard !changed(event, since: arguments.event) else { return eventChanged("mac.calendar_modify_event") }

        guard event.calendar.allowsContentModifications else {
            return CalendarArgumentError(action: "mac.calendar_modify_event", reason: "calendar_read_only").result
        }
        if arguments.start != nil || arguments.end != nil {
            guard let oldStart = event.startDate, let oldEnd = event.endDate,
                  !event.isAllDay || (arguments.start?.allDay != false && arguments.end?.allDay != false) else {
                return CalendarArgumentError(action: "mac.calendar_modify_event", reason: "An all-day span needs local dates.").result
            }
            let start = arguments.start?.at ?? oldStart
            let end: Date?
            if let given = arguments.end {
                end = given.at
            } else if event.isAllDay {
                let days = PIMEvent.days(from: oldStart, to: oldEnd)
                end = days.flatMap { Calendar.current.date(byAdding: .day, value: $0, to: start) }.map { Calendar.current.startOfDay(for: $0) }
            } else {
                end = start.addingTimeInterval(oldEnd.timeIntervalSince(oldStart))
            }
            guard let end, end > start else {
                return CalendarArgumentError(action: "mac.calendar_modify_event", reason: "end must be after start.").result
            }
            if arguments.start != nil { event.startDate = start }
            event.endDate = end
        }

        if let title = arguments.title { event.title = title }
        if let notes = arguments.notes { event.notes = notes }
        if let location = arguments.location { event.location = location }

        do {
            try store.save(event, consequences: turn?[ActConsequences.self])
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .object([
                "status": .string("failed"),
                "actionId": .string("mac.calendar_modify_event"),
                "reason": .string(error.localizedDescription),
            ])
        }

        return try PIMEvent(event).answer()
    }

    private static func eventChanged(_ action: String) -> JSONValue {
        CalendarArgumentError(action: action, reason: "event_changed: it is not as you saw it; read the calendar again before retrying").result
    }

    private static func occurrenceNeeded(_ action: String, _ expected: ExpectedEvent) -> JSONValue {
        guard expected.start == nil else { return eventChanged(action) }
        return CalendarArgumentError(action: action,
            reason: "occurrence_needed: the event recurs; give the event itself from calendar.upcoming as id, or {id, start_at}.").result
    }

    public static func calendarDeleteEvent(input: [String: JSONValue], handsBack: Bool, turn: Turn? = nil) async throws -> JSONValue {
        let actionId = "mac.calendar_delete_event"
        func failed(_ reason: String, effects: String = "none") -> JSONValue {
            .object(["status": .string("failed"), "actionId": .string(actionId), "effects": .string(effects), "reason": .string(reason)])
        }
        let expected: ExpectedEvent
        do { expected = try expectedEvent(input, action: actionId) }
        catch { return error.result }
        if let refusal = readRefusal(.event, actionId: actionId, handsBack: handsBack) { return refusal }
        guard let match = try await LocalPIMStore.occurrence(id: expected.id, expectedStart: expected.start) else {
            return failed("event_not_found")
        }
        guard let event = match.event else {
            return occurrenceNeeded(actionId, expected)
        }
        let store = LocalPIMStore(match.store)
        guard !changed(event, since: expected) else { return eventChanged(actionId) }
        guard event.calendar.allowsContentModifications else { return failed("calendar_read_only") }
        do {
            try store.remove(event, consequences: turn?[ActConsequences.self])
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return failed(error.localizedDescription, effects: "unknown")
        }
        return try ReceiptAnswer().answer()
    }
}
