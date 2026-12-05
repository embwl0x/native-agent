import SenseCore
import Foundation
@unsafe @preconcurrency import EventKit
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MacNerves
// Blueprint: | `LocalPIMConnectorActions+CalendarMutations.swift` | Checked EventKit calendar creation, modification and deletion. |

extension LocalPIMConnectorActions {
    public static func calendarCreateEvent(input: [String: JSONValue], handsBack: Bool) async throws -> JSONValue {
        let store = LocalPIMStore()
        let granted = try await store.requestCalendarAccess(.write)
        guard granted else {
            return permissionEnvelope(
                actionId: "mac.calendar_create_event",
                source: "calendar",
                status: calendarAuthorizationState(), mode: .write, handsBack: handsBack
            )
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
        guard let startDate = parseInputDate(input["start"]) else {
            return .object([
                "status": .string("failed"),
                "effects": .string("none"),
                "actionId": .string("mac.calendar_create_event"),
                "reason": .string("start needs a time like 2026-09-25T15:00 (local), one with Z or an offset, or epoch seconds."),
            ])
        }
        let endDate = parseInputDate(input["end"]) ?? startDate.addingTimeInterval(3600)
        guard endDate > startDate, input["end"] == nil || parseInputDate(input["end"]) != nil else {
            return .object(["status": .string("failed"), "effects": .string("none"), "reason": .string("end must be a valid time after start.")])
        }
        let notes = input["notes"]?.scalarText
        let location = input["location"]?.scalarText
        let calendarNameField = input["calendar_name"]
        let calendarName = calendarNameField?.scalarText?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if input["calendar_id"] != nil, input["calendar_id"]?.scalarText?.isEmpty != false {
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

        let isWriteOnly = LocalPIMStore.calendarIsWriteOnly
        let pickedCalendar: EKCalendar?
        if let calendarID = input["calendar_id"]?.scalarText, !calendarID.isEmpty {
            let calendars = isWriteOnly ? store.defaultCalendarForNewEvents.map { [$0] } ?? [] : store.calendars(for: .event)
            guard let matched = calendars.first(where: { $0.calendarIdentifier == calendarID }),
                  calendarName == nil || matched.title.caseInsensitiveCompare(calendarName!) == .orderedSame else {
                return .object(["status": .string(
                    "failed"), "effects": .string("none"), "reason": .string("calendar_id is unavailable or does not match calendar_name.")])
            }
            pickedCalendar = matched
        } else if isWriteOnly {
            guard input["calendar_id"] == nil || input["calendar_id"] == .null else {
                return .object(["status": .string(
                    "failed"), "effects": .string("none"), "reason": .string("calendar_id is unavailable or does not match calendar_name.")])
            }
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
                    "available": .array(calendars.map { .object(["title": .string($0.title), "calendarId": .string($0.calendarIdentifier)]) }),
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
                "reason": .string("No calendar available to write to"),
            ])
        }

        guard isWriteOnly || targetCalendar.allowsContentModifications else {
            return .object(["status": .string("failed"), "effects": .string("none"), "reason": .string("The selected calendar is read-only.")])
        }

        let event = store.makeEvent()
        event.title = title
        event.startDate = startDate
        event.endDate = endDate
        if let notes, !notes.isEmpty { event.notes = notes }
        if let location, !location.isEmpty { event.location = location }
        event.calendar = targetCalendar

        do {
            try store.save(event)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .object([
                "status": .string("failed"),
                "actionId": .string("mac.calendar_create_event"),
                "reason": .string(error.localizedDescription),
            ])
        }

        return .object([
            "status": .string("completed"),
            "actionId": .string("mac.calendar_create_event"),
            "source": .string("eventkit"),
            "eventId": .string(event.eventIdentifier ?? ""),
            "title": .string(NativeAppSecretRedactor.redactText(title)),
            "start": event.startDate.map { .string(iso($0)) } ?? .null,
            "end": event.endDate.map { .string(iso($0)) } ?? .null,
            "timeZone": .string(TimeZone.current.identifier),
            "calendar": .string(targetCalendar.title),
            "calendarId": .string(targetCalendar.calendarIdentifier),
            "usedDefaultCalendar": .bool(input["calendar_id"] == nil && !calendarNameSupplied),
            "invitations": .string("not_sent"),
        ])
    }

    struct CalendarModifyArguments {
        let id: String
        var expectedStart: Date?
        var title: String?
        var start: Date?
        var end: Date?
        var notes: String?
        var location: String?
        var fields: [String] = []
    }

    private static func calendarEventID(input: [String: JSONValue]) -> String? {
        for key in ["id", "event_id", "eventId"] {
            if let id = input[key]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
                return id
            }
        }
        return nil
    }

    static func calendarModifyArguments(input: [String: JSONValue]) throws(CalendarArgumentError) -> CalendarModifyArguments {
        func invalid(_ reason: String) -> CalendarArgumentError {
            CalendarArgumentError(action: "mac.calendar_modify_event", reason: reason)
        }
        guard let id = calendarEventID(input: input) else {
            throw invalid("Missing required field: id")
        }
        var arguments = CalendarModifyArguments(id: id)
        if input.keys.contains("expected_start") {
            guard let start = parseInputDate(input["expected_start"]) else {
                throw invalid("expected_start must be the observed startAt from calendar.upcoming, as ISO-8601 or epoch seconds.")
            }
            arguments.expectedStart = start
        }
        if input.keys.contains("title") {
            guard case .string(let raw) = input["title"] else {
                throw invalid("Invalid field: title (must be a non-empty string)")
            }
            let title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { throw invalid("Invalid field: title (must be a non-empty string)") }
            arguments.title = title
            arguments.fields.append("title")
        }
        if input.keys.contains("start") {
            guard let start = parseInputDate(input["start"]) else {
                throw invalid("start needs a time like 2026-09-25T15:00 (local), one with Z or an offset, or epoch seconds.")
            }
            arguments.start = start
            arguments.fields.append("start")
        }
        if input.keys.contains("end") {
            guard let end = parseInputDate(input["end"]) else {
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

    public static func calendarModifyEvent(input: [String: JSONValue], handsBack: Bool) async throws -> JSONValue {
        let arguments: CalendarModifyArguments
        do { arguments = try calendarModifyArguments(input: input) }
        catch { return error.result }
        let store = LocalPIMStore()
        // Modifying an event requires full access to read it first.
        let granted = try await store.requestCalendarAccess(.read)
        guard granted else {
            return permissionEnvelope(
                actionId: "mac.calendar_modify_event",
                source: "calendar",
                status: calendarAuthorizationState(), handsBack: handsBack
            )
        }

        guard let found = store.event(withIdentifier: arguments.id) else {
            return .object([
                "status": .string("failed"),
                "effects": .string("none"),
                "actionId": .string("mac.calendar_modify_event"),
                "reason": .string("event_not_found"),
                "detail": .string("No calendar event has that id, so nothing changed. List the calendar for current ids."),
            ])
        }
        guard let event = try await store.occurrence(of: found, expectedStart: arguments.expectedStart) else {
            return CalendarArgumentError(action: "mac.calendar_modify_event", reason:
                "event_changed: occurrence unavailable; refresh calendar.upcoming and pass its id and startAt as expected_start.").result
        }

        guard event.calendar.allowsContentModifications else {
            return CalendarArgumentError(action: "mac.calendar_modify_event", reason: "calendar_read_only").result
        }
        if arguments.start != nil || arguments.end != nil {
            guard let start = arguments.start ?? event.startDate, let end = arguments.end ?? event.endDate, end > start else {
                return CalendarArgumentError(action: "mac.calendar_modify_event", reason: "end must be after start.").result
            }
        }

        if let title = arguments.title { event.title = title }
        if let start = arguments.start { event.startDate = start }
        if let end = arguments.end { event.endDate = end }
        if let notes = arguments.notes { event.notes = notes }
        if let location = arguments.location { event.location = location }

        do {
            try store.save(event)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .object([
                "status": .string("failed"),
                "actionId": .string("mac.calendar_modify_event"),
                "reason": .string(error.localizedDescription),
            ])
        }

        var receipt: [String: JSONValue] = [
            "status": .string("completed"),
            "actionId": .string("mac.calendar_modify_event"),
            "source": .string("eventkit"),
            "eventId": .string(event.eventIdentifier ?? arguments.id),
            "start": event.startDate.map { .string(iso($0)) } ?? .null,
            "end": event.endDate.map { .string(iso($0)) } ?? .null,
            "timeZone": .string(TimeZone.current.identifier),
            "fields_updated": .array(arguments.fields.map { .string($0) }),
        ]
        if arguments.title != nil { receipt["title"] = event.title.map { .string(NativeAppSecretRedactor.redactText($0)) } ?? .null }
        if arguments.location != nil { receipt["location"] = event.location.map { .string(NativeAppSecretRedactor.redactText($0)) } ?? .null }
        if arguments.notes != nil { receipt["notesPreview"] = event.notes.map { .string(String(NativeAppSecretRedactor.redactText($0).prefix(300))) } ?? .null }
        return .object(receipt)
    }

    /// Reject invalid preconditions before prompting for access or mutating.
    static func calendarDeleteExpectation(input: [String: JSONValue]) throws(CalendarArgumentError) -> (id: String, title: String, start: Date) {
        guard let id = calendarEventID(input: input), let title = input["expected_title"]?.scalarText,
              let start = parseInputDate(input["expected_start"]) else {
            throw CalendarArgumentError(action: "mac.calendar_delete_event",
                reason: "Provide exact id, expected_title, and expected_start from mac_calendar_list_upcoming.")
        }
        return (id, title, start)
    }

    static func calendarDeleteMatches(title: String?, start: Date?, expectedTitle: String, expectedStart: Date) -> Bool {
        guard let start else { return false }
        return NativeAppSecretRedactor.redactText(title ?? "(Untitled event)") == expectedTitle
            && abs(start.timeIntervalSince(expectedStart)) < 1
    }

    public static func calendarDeleteEvent(input: [String: JSONValue], handsBack: Bool) async throws -> JSONValue {
        let actionId = "mac.calendar_delete_event"
        func failed(_ reason: String, effects: String = "none") -> JSONValue {
            .object(["status": .string("failed"), "actionId": .string(actionId), "effects": .string(effects), "reason": .string(reason)])
        }
        let expected: (id: String, title: String, start: Date)
        do { expected = try calendarDeleteExpectation(input: input) }
        catch { return error.result }
        let store = LocalPIMStore()
        guard try await store.requestCalendarAccess(.read) else {
            return permissionEnvelope(actionId: actionId, source: "calendar", status: calendarAuthorizationState(), handsBack: handsBack)
        }
        guard let found = store.event(withIdentifier: expected.id) else {
            return failed("event_not_found")
        }
        guard let event = try await store.occurrence(of: found, expectedStart: expected.start) else {
            return failed("event_changed: occurrence unavailable; refresh the event and confirm its id and start before retrying")
        }
        guard calendarDeleteMatches(title: event.title, start: event.startDate,
                                    expectedTitle: expected.title, expectedStart: expected.start) else {
            return failed("event_changed: refresh the event and confirm the intended occurrence before retrying")
        }
        guard event.calendar.allowsContentModifications else { return failed("calendar_read_only") }
        do {
            try store.remove(event)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return failed(error.localizedDescription, effects: "unknown")
        }
        return .object([
            "status": .string("completed"), "actionId": .string(actionId),
            "source": .string("eventkit"), "eventId": .string(expected.id),
            "scope": .string("this_event"),
        ])
    }
}
