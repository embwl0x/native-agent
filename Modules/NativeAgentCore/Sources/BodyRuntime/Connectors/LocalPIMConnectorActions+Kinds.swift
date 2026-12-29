import Foundation
@unsafe @preconcurrency import EventKit
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MacNerves
// Blueprint: | `LocalPIMConnectorActions+Kinds.swift` | The reminder, reminder list, event and calendar every Reminders and Calendar action answers with |

struct PIMReminder: DoorThing {
    static let kind = "reminder"
    static let seen = ["title"]
    let id: String
    let title: String
    let list: String
    let listID: String
    let completed: Bool
    let dueAt: String?
    let allDay: Bool?
    let overdue: Bool?
    let completedAt: String?
    let modifiedAt: String?
    let priority: Int?
    let notes: String?
    let notesTruncated: Bool?

    init(_ reminder: EKReminder) {
        self.init(reminder, due: LocalPIMConnectorActions.reminderDue(reminder), now: Date(), notesLimit: .max)
    }

    init(_ reminder: EKReminder, due: LocalPIMConnectorActions.Time?, now: Date, notesLimit: Int) {
        id = reminder.calendarItemIdentifier
        title = Self.title(reminder)
        list = reminder.calendar.title
        listID = reminder.calendar.calendarIdentifier
        completed = reminder.isCompleted
        dueAt = due.map { LocalPIMConnectorActions.iso($0.at) }
        allDay = due?.allDay
        overdue = !reminder.isCompleted && due?.overdue(at: now) == true ? true : nil
        completedAt = reminder.completionDate.map(LocalPIMConnectorActions.iso)
        modifiedAt = (reminder.lastModifiedDate ?? reminder.creationDate).map(LocalPIMConnectorActions.iso)
        priority = reminder.priority == 0 ? nil : reminder.priority
        (notes, notesTruncated) = PIMNotes.told(reminder.notes, limit: notesLimit)
    }

    static func title(_ reminder: EKReminder) -> String {
        NativeAppSecretRedactor.redactText(reminder.title ?? "(Untitled reminder)")
    }
}

struct PIMReminderList: DoorThing {
    static let kind = "reminder_list"
    let id: String
    let name: String
    let account: String
    let writable: Bool
    let open: Int?

    init(_ list: EKCalendar, open: Int? = nil) {
        id = list.calendarIdentifier
        name = list.title
        account = list.source.title
        writable = list.allowsContentModifications
        self.open = open
    }
}

struct PIMCalendar: DoorThing {
    static let kind = "calendar"
    let id: String
    let name: String
    let account: String
    let writable: Bool

    init(_ calendar: EKCalendar) {
        id = calendar.calendarIdentifier
        name = calendar.title
        account = calendar.source.title
        writable = calendar.allowsContentModifications
    }
}

struct PIMEvent: DoorThing {
    static let kind = "event"
    static let seen = ["title", "start_at"]

    struct Person: DoorAnswer {
        let name: String?
        let url: String

        init(_ person: EKParticipant) {
            name = person.name?.trimmedNonEmpty.map(NativeAppSecretRedactor.redactText)
            url = NativeAppSecretRedactor.redactText(person.url.absoluteString)
        }
    }

    let id: String
    let title: String
    let startAt: String?
    let endAt: String?
    let allDay: Bool
    let calendar: String
    let calendarID: String
    let recurring: Bool
    let availability: String
    var room: String?
    let eventStatus: String
    let location: String?
    let notes: String?
    let notesTruncated: Bool?
    let url: String?
    let organizer: Person?
    let attendees: [Person]?
    let attendeesTruncated: Bool?
    let modifiedAt: String?

    init(_ event: EKEvent) {
        id = event.eventIdentifier ?? ""
        title = Self.title(event)
        startAt = event.startDate.map(LocalPIMConnectorActions.iso)
        endAt = Self.end(event).map(LocalPIMConnectorActions.iso)
        allDay = event.isAllDay
        calendar = event.calendar.title
        calendarID = event.calendar.calendarIdentifier
        recurring = event.hasRecurrenceRules || event.isDetached
        availability = LocalPIMConnectorActions.eventAvailability(event.availability)
        eventStatus = switch event.status {
        case .none: "none"
        case .confirmed: "confirmed"
        case .tentative: "tentative"
        case .canceled: "canceled"
        @unknown default: "unknown"
        }
        location = Self.place(event)
        (notes, notesTruncated) = PIMNotes.told(event.notes, limit: 300)
        url = event.url.map { NativeAppSecretRedactor.redactText($0.absoluteString) }
        organizer = event.organizer.map(Person.init)
        attendees = event.attendees.map { $0.prefix(20).map(Person.init) }
        attendeesTruncated = event.attendees.flatMap { $0.count > 20 ? true : nil }
        modifiedAt = event.lastModifiedDate.map(LocalPIMConnectorActions.iso)
    }

    static func place(_ event: EKEvent) -> String? {
        event.location.flatMap { $0.isEmpty ? nil : NativeAppSecretRedactor.redactText($0) }
    }

    static func end(_ event: EKEvent) -> Date? {
        event.endDate.flatMap { event.isAllDay ? exclusiveEnd($0) : $0 }
    }

    static func exclusiveEnd(_ end: Date) -> Date? {
        let calendar = Calendar.current
        return calendar.startOfDay(for: end) == end ? end : calendar.dateInterval(of: .day, for: end)?.end
    }

    static func days(from start: Date, to end: Date) -> Int? {
        let calendar = Calendar.current
        guard let finish = exclusiveEnd(end) else { return nil }
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: start), to: finish).day
    }

    static func title(_ event: EKEvent) -> String {
        NativeAppSecretRedactor.redactText(event.title ?? "(Untitled event)")
    }
}

private enum PIMNotes {
    static func told(_ notes: String?, limit: Int) -> (String?, Bool?) {
        guard let notes, !notes.isEmpty else { return (nil, nil) }
        let whole = NativeAppSecretRedactor.redactText(notes)
        return whole.count > limit ? (String(whole.prefix(limit)), true) : (whole, nil)
    }
}

struct RemindersAnswer: DoorAnswer {
    struct Page: DoorAnswer {
        let reminders: [PIMReminder]
        let count: Int
        let total: Int
        let offset: Int
        let nextOffset: Int?
    }

    let reminders: [PIMReminder]
    let count: Int
    let total: Int
    let offset: Int
    let nextOffset: Int?
    let before: Page?
    let onOrAfter: Page?
    let includeCompleted: Bool
    let completedHidden: Int?
    let hint: String?
}

struct RemindersDueAnswer: DoorAnswer {
    struct Part: DoorAnswer {
        let reminders: [PIMReminder]
        let count: Int
        let returnedCount: Int
        let hasMore: Bool
    }

    let today: Part
    let overdue: Part
    let summary: String
    let count: Int
    let total: Int
    let hasMore: Bool
    let dueStart: String
    let dueEnd: String
    let includeCompleted: Bool
}

struct ReminderListsAnswer: DoorAnswer {
    let lists: [PIMReminderList]
    let count: Int
}

struct EventsAnswer: DoorAnswer {
    let events: [PIMEvent]
    let count: Int
    let total: Int
    let agendaCount: Int?
    let truncated: Bool
    let rangeStart: String
    let rangeEnd: String
    let day: String?
    let hoursAhead: Int?
    let message: String?
    var nextWindowEntry: Double?
}

struct CalendarsAnswer: DoorAnswer {
    let calendars: [PIMCalendar]
}

struct FreeBusyAnswer: DoorAnswer {
    var room: String?
    struct Interval: DoorAnswer {
        let startAt: String?
        let endAt: String?
        let availability: String
    }

    struct Calendar: DoorAnswer {
        let id: String
        let name: String
        let availability: String
        let intervals: [Interval]
    }

    let calendars: [Calendar]
    let rangeStart: String
    let rangeEnd: String
}
