import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
import MacNerves
import SenseCore
// Blueprint: | `PersonalAppActions+Calendar.swift` | Calendar schemas and dispatch bindings |

private struct MacCalendarFreeBusyArgs: ForwardedIntegrationArgs {
    static let calendarIDsField = DoorFieldDescriptor.things("calendar_ids", PIMCalendar.self, "Omit to check every calendar.", maxItems: 50)
    static let startField = DoorFieldDescriptor("start", ActionDescriptor.stringOrIntSchema("Window start: a local date word, ISO-8601, or epoch seconds."), required: true)
    static let endField = DoorFieldDescriptor("end", ActionDescriptor.stringOrIntSchema("Window end after start: a local date word, ISO-8601, or epoch seconds."), required: true)
    static let doorFields = [calendarIDsField, startField, endField]
    let wire: [String: JSONValue]
}

private struct MacCalendarListUpcomingArgs: ForwardedIntegrationArgs {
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
    static let calendarIDField = DoorFieldDescriptor.thing("calendar_id", PIMCalendar.self, "Only this calendar.")
    static let doorFields = [dayField, rangeField, hoursAheadField, daysField, limitField, calendarNameField, calendarIDField]
    let wire: [String: JSONValue]
}

private struct MacCalendarCreateEventArgs: ForwardedIntegrationArgs {
    static let titleField = DoorFieldDescriptor.string("title", "Title.", required: true)
    static let startField = DoorFieldDescriptor("start", ActionDescriptor.stringOrIntSchema("Local day, ISO time or epoch seconds."), required: true)
    static let endField = DoorFieldDescriptor("end", ActionDescriptor.stringOrIntSchema("Exclusive. Default one day or one hour."), required: false)
    static let allDayField = DoorFieldDescriptor("all_day", ToolSchema.boolSchema("Defaults true for a day. Use dates only if true."), required: false)
    static let notesField = DoorFieldDescriptor.string("notes", "Notes.")
    static let locationField = DoorFieldDescriptor.string("location", "Location.")
    static let calendarNameField = DoorFieldDescriptor.string("calendar_name", "Unique exact name instead of calendar_id.")
    static let calendarIDField = DoorFieldDescriptor.thing("calendar_id", PIMCalendar.self, """
        The calendar, from calendar.calendars. Required with full access unless a unique exact calendar_name is \
        supplied. With write-only access, omit calendar_id and calendar_name to use the system default.
        """)
    static let doorFields = [titleField, startField, endField, allDayField, notesField, locationField, calendarNameField, calendarIDField]
    let wire: [String: JSONValue]
}

private struct MacCalendarModifyEventArgs: ForwardedIntegrationArgs {
    static let idField = DoorFieldDescriptor.thing("id", PIMEvent.self, "The event; a recurring one is this occurrence. Its bare id does for one that does not recur.", required: true)
    static let titleField = DoorFieldDescriptor.string("title", "New event title.")
    static let startField = DoorFieldDescriptor("start", ActionDescriptor.stringOrIntSchema("New start time: a local date word, ISO-8601, or epoch seconds."), required: false)
    static let endField = DoorFieldDescriptor("end", ActionDescriptor.stringOrIntSchema("New end time: a local date word, ISO-8601, or epoch seconds."), required: false)
    static let notesField = DoorFieldDescriptor.string("notes", "New notes/body text.")
    static let locationField = DoorFieldDescriptor.string("location", "New location.")
    static let clearFieldsField = DoorFieldDescriptor("clear_fields", ToolSchema.obj([("type", .string("array")), ("items", ToolSchema.enumStringSchema(["notes", "location"])),
        ("description", .string("Fields to empty on the event. A field also given a value keeps that value."))]), required: false)
    static let doorFields = [idField, titleField, startField, endField, notesField, locationField, clearFieldsField]
    let wire: [String: JSONValue]
}

private struct MacCalendarDeleteEventArgs: ForwardedIntegrationArgs {
    static let doorFields = [MacCalendarModifyEventArgs.idField]
    let wire: [String: JSONValue]
}

extension PersonalAppActions {
    static func calendarReads() -> [ActionDescriptor] {
        [
            ActionDescriptor(EmptyPersonalIntegrationArgs.self, name: "mac_calendar_calendars", answers: CalendarsAnswer.self,
                run: EmptyPersonalIntegrationArgs.run, toolClass: .read, reach: .person, capabilities: [.toolCall],
                macIntegration: .init(MacIntegrationID.calendar, .read),
                description: """
                    List Apple calendars with their accounts, even empty calendars. Calendar Read and full access. Choose a \
                    destination explicitly by ID.
                    """
            ),
            ActionDescriptor(MacCalendarFreeBusyArgs.self, name: "mac_calendar_free_busy", answers: FreeBusyAnswer.self,
                run: MacCalendarFreeBusyArgs.run, toolClass: .read, reach: .person, capabilities: [.toolCall],
                macIntegration: .init(MacIntegrationID.calendar, .read),
                description: """
                    Check availability in Apple Calendar only, all calendars or exact IDs, up to 31 days. Includes tentative \
                    and unavailable intervals; unsupported availability is unknown, never free. Date words today, tomorrow, yesterday, this week \
                    and next week mean the start of that period on this Mac. Calendar Read and full access.
                    """
            ),
            ActionDescriptor(MacCalendarListUpcomingArgs.self, name: "mac_calendar_list_upcoming", answers: EventsAnswer.self,
                run: MacCalendarListUpcomingArgs.run, toolClass: .read, reach: .person,
                macIntegration: .init(MacIntegrationID.calendar, .read),
                description: """
                    Apple Calendar events. Other apps/sites via mac.apps and mac.look. count shown, total matched. agenda_count groups copies shown. \
                    day for date, range for span or days for 1–30 days.
                    """
            ),
        ]
    }

    static func calendarWrites() -> [ActionDescriptor] {
        [
            ActionDescriptor(MacCalendarCreateEventArgs.self, name: "mac_calendar_create_event", answers: PIMEvent.self,
                run: MacCalendarCreateEventArgs.run,
                toolClass: .write, reach: .person, capabilities: [.filesystemWrite, .outsideAppDataWrite, .toolCall],
                macIntegration: .init(MacIntegrationID.calendar, .write), thing: .makes,
                description: """
                    Add to Apple Calendar without invitations. Calendar Write. Today, tomorrow, yesterday, this week and next week start locally.
                    """
            ),
            ActionDescriptor(MacCalendarModifyEventArgs.self, name: "mac_calendar_modify_event", answers: PIMEvent.self,
                run: MacCalendarModifyEventArgs.run, toolClass: .write, reach: .person,
                macIntegration: .init(MacIntegrationID.calendar, .write),
                description: """
                    Edit one occurrence. Start alone keeps duration. Pass the event to guard against moves and renames. Calendar Write.
                    """
            ),
            ActionDescriptor(MacCalendarDeleteEventArgs.self, name: "mac_calendar_delete_event", answers: ReceiptAnswer.self,
                run: MacCalendarDeleteEventArgs.run,
                toolClass: .destructive, reach: .person, capabilities: [.destructive, .filesystemDelete, .outsideAppDataWrite, .toolCall],
                macIntegration: .init(MacIntegrationID.calendar, .write), thing: .removes,
                description: """
                    Delete a calendar event; exactly one occurrence, never a recurring series. Given the event itself, one that moved or was \
                    renamed since is not deleted. Requires Calendar → Write and EventKit full access.
                    """
            ),
        ]
    }
}
