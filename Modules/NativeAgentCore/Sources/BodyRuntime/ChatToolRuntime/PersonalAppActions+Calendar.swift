import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
import MacNerves
import SenseCore
// Blueprint: | `PersonalAppActions+Calendar.swift` | Calendar schemas and dispatch bindings |

private struct MacCalendarFreeBusyArgs: PersonalIntegrationArgs {
    static let calendarIDsField = DoorFieldDescriptor("calendar_ids", ToolSchema.obj([("type", .string("array")), ("items", ToolSchema.strSchema()), ("minItems", .int(1)), ("maxItems",
        .int(50)), ("description", .string("Optional; omit to check every calendar."))]), required: false)
    static let startField = DoorFieldDescriptor("start", ActionDescriptor.stringOrIntSchema("Window start: a local date word, ISO-8601, or epoch seconds."), required: true)
    static let endField = DoorFieldDescriptor("end", ActionDescriptor.stringOrIntSchema("Window end after start: a local date word, ISO-8601, or epoch seconds."), required: true)
    static let doorFields = [calendarIDsField, startField, endField]
    let calendarIDs: [String]?
    let start: DoorStringOrInteger
    let end: DoorStringOrInteger

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        calendarIDs = try door.strings(Self.calendarIDsField)
        start = try door.requiredStringOrInteger(Self.startField)
        end = try door.requiredStringOrInteger(Self.endField)
    }

    var wire: [String: JSONValue] {
        [
            Self.calendarIDsField.name: calendarIDs.map { .array($0.map(JSONValue.string)) },
            Self.startField.name: start.wire,
            Self.endField.name: end.wire,
        ].compactMapValues { $0 }
    }
}

private struct MacCalendarListUpcomingArgs: PersonalIntegrationArgs {
    static let dayField = DoorFieldDescriptor.string("day", "Local day or week: today, tomorrow, yesterday, this week, next week, or YYYY-MM-DD.")
    static let rangeField = DoorFieldDescriptor.string("range", """
        Natural local range: today, tomorrow, yesterday, this week, next week, or next N days (1–30). Takes precedence over day and \
        hours_ahead; this week runs from now to the end of the local calendar week; next week is the whole following calendar \
        week.
        """)
    static let hoursAheadField = DoorFieldDescriptor("hours_ahead", ToolSchema.intSchema("Lookahead window in hours (1-720, default 24)."), required: false)
    static let daysField = DoorFieldDescriptor("days", ToolSchema.intSchema("Optional: the next N days (1–30), same as range 'next N days'."), required: false)
    static let limitField = DoorFieldDescriptor("limit", ToolSchema.intSchema("Maximum events to return (1-100, default 20)."), required: false)
    static let calendarNameField = DoorFieldDescriptor.string("calendar_name", "Optional filter — return events only from this calendar.")
    static let calendarIDField = DoorFieldDescriptor.string("calendar_id", "Optional exact EventKit calendar ID from calendar.calendars.")
    static let doorFields = [dayField, rangeField, hoursAheadField, daysField, limitField, calendarNameField, calendarIDField]
    let day: String?
    let range: String?
    let hoursAhead: DoorNumberLiteral?
    let days: DoorNumberLiteral?
    let limit: DoorNumberLiteral?
    let calendarName: String?
    let calendarID: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        day = try door.string(Self.dayField)
        range = try door.string(Self.rangeField)
        hoursAhead = try door.numberLiteral(Self.hoursAheadField)
        days = try door.numberLiteral(Self.daysField)
        limit = try door.numberLiteral(Self.limitField)
        calendarName = try door.string(Self.calendarNameField)
        calendarID = try door.string(Self.calendarIDField)
    }

    var wire: [String: JSONValue] {
        [
            Self.dayField.name: day.map(JSONValue.string),
            Self.rangeField.name: range.map(JSONValue.string),
            Self.hoursAheadField.name: hoursAhead?.wire,
            Self.daysField.name: days?.wire,
            Self.limitField.name: limit?.wire,
            Self.calendarNameField.name: calendarName.map(JSONValue.string),
            Self.calendarIDField.name: calendarID.map(JSONValue.string),
        ].compactMapValues { $0 }
    }
}

private struct MacCalendarCreateEventArgs: PersonalIntegrationArgs {
    static let titleField = DoorFieldDescriptor.string("title", "Event title (required).", required: true)
    static let startField = DoorFieldDescriptor("start", ActionDescriptor.stringOrIntSchema("Start time: a local date word, ISO-8601, or epoch seconds."), required: true)
    static let endField = DoorFieldDescriptor("end", ActionDescriptor.stringOrIntSchema("End time: a local date word, ISO-8601, or epoch seconds. Defaults to start + 1 hour."), required: false)
    static let notesField = DoorFieldDescriptor.string("notes", "Optional notes / description.")
    static let locationField = DoorFieldDescriptor.string("location", "Optional location string.")
    static let calendarNameField = DoorFieldDescriptor.string("calendar_name", "Unique exact calendar name, only when calendar_id is omitted; ambiguous names fail.")
    static let calendarIDField = DoorFieldDescriptor.string("calendar_id", """
        Explicit EventKit calendar ID from calendar.calendars. Required with full access unless a unique exact calendar_name is \
        supplied. With write-only access, omit calendar_id and calendar_name to use the system default.
        """)
    static let doorFields = [titleField, startField, endField, notesField, locationField, calendarNameField, calendarIDField]
    let title: String
    let start: DoorStringOrInteger
    let end: DoorStringOrInteger?
    let notes: String?
    let location: String?
    let calendarName: String?
    let calendarID: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        title = try door.requiredString(Self.titleField)
        start = try door.requiredStringOrInteger(Self.startField)
        end = try door.stringOrInteger(Self.endField)
        notes = try door.string(Self.notesField)
        location = try door.string(Self.locationField)
        calendarName = try door.string(Self.calendarNameField)
        calendarID = try door.string(Self.calendarIDField)
    }

    var wire: [String: JSONValue] {
        [
            Self.titleField.name: .string(title),
            Self.startField.name: start.wire,
            Self.endField.name: end?.wire,
            Self.notesField.name: notes.map(JSONValue.string),
            Self.locationField.name: location.map(JSONValue.string),
            Self.calendarNameField.name: calendarName.map(JSONValue.string),
            Self.calendarIDField.name: calendarID.map(JSONValue.string),
        ].compactMapValues { $0 }
    }
}

private struct MacCalendarModifyEventArgs: PersonalIntegrationArgs {
    static let idField = DoorFieldDescriptor.string("id", "EKEvent identifier from calendar.upcoming (required).", required: true)
    static let expectedStartField = DoorFieldDescriptor("expected_start", ActionDescriptor.stringOrIntSchema("""
        Observed startAt from calendar.upcoming; required for recurring occurrences. ISO-8601 or epoch seconds.
        """), required: false)
    static let titleField = DoorFieldDescriptor.string("title", "New event title.")
    static let startField = DoorFieldDescriptor("start", ActionDescriptor.stringOrIntSchema("New start time: a local date word, ISO-8601, or epoch seconds."), required: false)
    static let endField = DoorFieldDescriptor("end", ActionDescriptor.stringOrIntSchema("New end time: a local date word, ISO-8601, or epoch seconds."), required: false)
    static let notesField = DoorFieldDescriptor.string("notes", "New notes/body text.")
    static let locationField = DoorFieldDescriptor.string("location", "New location.")
    static let clearFieldsField = DoorFieldDescriptor("clear_fields", ToolSchema.obj([("type", .string("array")), ("items", ToolSchema.enumStringSchema(["notes", "location"])),
        ("description", .string("Fields to empty on the event. A field also given a value keeps that value."))]), required: false)
    static let doorFields = [idField, expectedStartField, titleField, startField, endField, notesField, locationField, clearFieldsField]
    let id: String
    let expectedStart: DoorStringOrInteger?
    let title: String?
    let start: DoorStringOrInteger?
    let end: DoorStringOrInteger?
    let notes: String?
    let location: String?
    let clearFields: [String]?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        id = try door.requiredString(Self.idField)
        expectedStart = try door.stringOrInteger(Self.expectedStartField)
        title = try door.string(Self.titleField)
        start = try door.stringOrInteger(Self.startField)
        end = try door.stringOrInteger(Self.endField)
        notes = try door.string(Self.notesField)
        location = try door.string(Self.locationField)
        clearFields = try door.strings(Self.clearFieldsField)
    }

    var wire: [String: JSONValue] {
        [
            Self.idField.name: .string(id),
            Self.expectedStartField.name: expectedStart?.wire,
            Self.titleField.name: title.map(JSONValue.string),
            Self.startField.name: start?.wire,
            Self.endField.name: end?.wire,
            Self.notesField.name: notes.map(JSONValue.string),
            Self.locationField.name: location.map(JSONValue.string),
            Self.clearFieldsField.name: clearFields.map { .array($0.map(JSONValue.string)) },
        ].compactMapValues { $0 }
    }
}

private struct MacCalendarDeleteEventArgs: PersonalIntegrationArgs {
    static let idField = DoorFieldDescriptor.string("id", "Exact EKEvent identifier from calendar.upcoming.", required: true)
    static let expectedTitleField = DoorFieldDescriptor.string("expected_title", "Exact title observed for this event.", required: true)
    static let expectedStartField = DoorFieldDescriptor("expected_start", ActionDescriptor.stringOrIntSchema("Observed start time, ISO-8601 or epoch seconds."), required: true)
    static let doorFields = [idField, expectedTitleField, expectedStartField]
    let id: String
    let expectedTitle: String
    let expectedStart: DoorStringOrInteger

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        id = try door.requiredString(Self.idField)
        expectedTitle = try door.requiredString(Self.expectedTitleField)
        expectedStart = try door.requiredStringOrInteger(Self.expectedStartField)
    }

    var wire: [String: JSONValue] {
        [
            Self.idField.name: .string(id),
            Self.expectedTitleField.name: .string(expectedTitle),
            Self.expectedStartField.name: expectedStart.wire,
        ]
    }
}

extension PersonalAppActions {
    static func calendarReads() -> [ActionDescriptor] {
        [
            ActionDescriptor(EmptyPersonalIntegrationArgs.self, name: "mac_calendar_calendars",
                run: EmptyPersonalIntegrationArgs.run, toolClass: .read, reach: .person, capabilities: [.toolCall],
                macIntegration: .init(MacIntegrationID.calendar, .read),
                description: """
                    List the calendars you can see, including calendars with no upcoming events. Returns local Calendar names, stable IDs and \
                    write access. Requires Calendar Read and full EventKit access. Choose a \
                    destination explicitly by ID.
                    """
            ),
            ActionDescriptor(MacCalendarFreeBusyArgs.self, name: "mac_calendar_free_busy",
                run: MacCalendarFreeBusyArgs.run, toolClass: .read, reach: .person, capabilities: [.toolCall],
                macIntegration: .init(MacIntegrationID.calendar, .read),
                description: """
                    Check local free/busy across every calendar (or the exact EventKit calendar IDs given) over at most 31 days. Includes tentative \
                    and unavailable intervals; unsupported availability is unknown, never free. Date words today, tomorrow, yesterday, this week \
                    and next week mean the start of that period on this Mac. Requires Calendar Read and full EventKit access.
                    """
            ),
            ActionDescriptor(MacCalendarListUpcomingArgs.self, name: "mac_calendar_list_upcoming",
                run: MacCalendarListUpcomingArgs.run, toolClass: .read, reach: .person,
                macIntegration: .init(MacIntegrationID.calendar, .read),
                description: """
                    See what's coming up on the calendar. Use calendar.calendars to see which calendars are available. Event rows include title, \
                    times, calendar, location, status and recurrence. \
                    EventKit can also supply a meeting URL, organizer and up to 20 attendees. attendeesTruncated marks a longer list. \
                    count is the number returned, total counts all matches, and truncated indicates more matches. For a local date, pass day. \
                    For a named range or a number of days (1 to 30), use range or days, never both.
                    """
            ),
        ]
    }

    static func calendarWrites() -> [ActionDescriptor] {
        [
            ActionDescriptor(MacCalendarCreateEventArgs.self, name: "mac_calendar_create_event",
                run: MacCalendarCreateEventArgs.run,
                toolClass: .write, reach: .person, capabilities: [.filesystemWrite, .outsideAppDataWrite, .toolCall],
                macIntegration: .init(MacIntegrationID.calendar, .write), makes: "eventId",
                description: """
                    Create a local Calendar entry via EventKit; this does not send invitations. With full access, choose an explicit destination; \
                    with write-only access, omit calendar_id and calendar_name to use the system default. Requires Calendar Write permission. \
                    Date words today, tomorrow, yesterday, this week and next week mean the start of that period on this Mac.
                    """
            ),
            ActionDescriptor(MacCalendarModifyEventArgs.self, name: "mac_calendar_modify_event",
                run: MacCalendarModifyEventArgs.run, toolClass: .write, reach: .person,
                macIntegration: .init(MacIntegrationID.calendar, .write),
                description: """
                    Modify one calendar event occurrence. Requires id from calendar.upcoming; recurring events also require its startAt as \
                    expected_start. A moved occurrence is refused. Pass only the fields to change. Requires \
                    Calendar → Write permission.
                    """
            ),
            ActionDescriptor(MacCalendarDeleteEventArgs.self, name: "mac_calendar_delete_event",
                run: MacCalendarDeleteEventArgs.run,
                toolClass: .destructive, reach: .person, capabilities: [.destructive, .filesystemDelete, .outsideAppDataWrite, .toolCall],
                macIntegration: .init(MacIntegrationID.calendar, .write), removes: "id",
                description: """
                    Delete exactly one calendar event occurrence by id from calendar.upcoming. Requires the observed title and start as \
                    preconditions; a changed event is not deleted. Never deletes a recurring series. Requires Calendar → Write and EventKit full \
                    access. Use only for an explicitly requested deletion.
                    """
            ),
        ]
    }
}
