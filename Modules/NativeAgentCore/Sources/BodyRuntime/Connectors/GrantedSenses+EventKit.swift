@unsafe @preconcurrency import EventKit
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `GrantedSenses+EventKit.swift` | Calendar and Reminders as the granted senses hold them: the coming days with a series as one thing, open reminders, what became of an item that is no longer there, and whose words each one is |

extension GrantedSenses {
    private static let calendarDays = 60

    static func shown(_ date: Date, allDay: Bool = false) -> String {
        let day = Date.FormatStyle.dateTime.weekday(.abbreviated).day().month(.abbreviated)
        return date.formatted(allDay ? day : day.hour().minute())
    }

    private static func quoted(_ title: String, or empty: String) -> String { title.isEmpty ? empty : "\"" + title + "\"" }

    @concurrent static func calendar(held: Held?, at now: Date) async -> Reading? {
        let store = EKEventStore()
        let calendars = store.calendars(for: .event)
        guard !calendars.isEmpty else { return nil }
        let start = Calendar.current.startOfDay(for: now), end = now.addingTimeInterval(Double(calendarDays) * 86_400)
        let events = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: calendars))
            .sorted { $0.startDate < $1.startDate }
        var items: [String: Item] = [:]
        for event in events {
            let series = isSeries(event)
            if series, event.endDate <= now { continue }
            let id = identity(event)
            guard items[id] == nil else { continue }
            let organizer = event.organizer.flatMap { $0.isCurrentUser ? nil : $0.name }.map { line($0) }
            items[id] = Item(id: id, digest: digest(content(event, series: series)), words: words(event, series: series),
                outside: outside(event), names: [event.eventIdentifier ?? ""],
                who: organizer.flatMap { $0.isEmpty ? nil : $0 }, starts: event.startDate, ends: event.endDate, born: event.creationDate,
                place: event.calendar.calendarIdentifier)
        }
        let known = Set(calendars.map(\.calendarIdentifier))
        var departed: [String: Departure] = [:]
        for (id, mark) in held?.marks ?? [:] where items[id] == nil {
            guard mark.ends.map({ $0 > now }) ?? true else { departed[id] = .done; continue }
            guard let place = mark.place, known.contains(place) else { departed[id] = .unknown; continue }
            guard let event = store.calendarItem(withIdentifier: String(id.prefix { $0 != "@" })) as? EKEvent else {
                departed[id] = .removed
                continue
            }
            departed[id] = id.contains("@") ? .removed : isSeries(event) ? .unknown
                : .moved(words(event, series: false), digest: digest(content(event, series: false)))
        }
        return Reading(items: Array(items.values), departed: departed, at: now, through: end)
    }

    private static func outside(_ event: EKEvent) -> Bool {
        event.calendar.type == .subscription || (event.organizer.map { !$0.isCurrentUser } ?? (event.calendar.type != .local))
    }

    static func versions(_ event: EKEvent) -> [String] {
        (event.hasRecurrenceRules || event.isDetached ? [true, false] : [false]).map { digest(content(event, series: $0)) }
    }

    static func version(_ reminder: EKReminder) -> String {
        reminder.isCompleted ? OwnPIMWrites.done : digest([reminder.title ?? "", reminder.dueDateComponents.map(day) ?? ""])
    }

    private static func isSeries(_ event: EKEvent) -> Bool { event.hasRecurrenceRules && !event.isDetached }

    private static func identity(_ event: EKEvent) -> String {
        guard event.isDetached else { return event.calendarItemIdentifier }
        let moment: Date = event.occurrenceDate ?? event.startDate
        return event.calendarItemIdentifier + "@" + String(Int64(moment.timeIntervalSince1970))
    }

    private static func content(_ event: EKEvent, series: Bool) -> [String] {
        let when: [String], length = event.endDate.timeIntervalSince(event.startDate)
        let lasts = event.isAllDay ? PIMEvent.days(from: event.startDate, to: event.endDate).map { "\($0) days" } ?? "unknown" : String(Int(length))
        if series {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = event.timeZone ?? .current
            let clock = calendar.dateComponents([.hour, .minute, .weekday], from: event.startDate)
            when = ["\(clock.hour ?? 0):\(clock.minute ?? 0)", lasts]
                + (event.recurrenceRules ?? []).map { rule in
                    let days = rule.daysOfTheWeek?.map { String($0.dayOfTheWeek.rawValue) }.sorted().joined(separator: ",")
                    let weekly = rule.frequency == .weekly ? String(clock.weekday ?? 0) : ""
                    return "\(rule.frequency.rawValue)/\(rule.interval)/\(days ?? weekly)/\(rule.recurrenceEnd?.endDate?.timeIntervalSince1970 ?? 0)"
                }
        } else {
            when = [event.isAllDay ? day(Calendar.current.dateComponents([.year, .month, .day], from: event.startDate))
                : String(Int64(event.startDate.timeIntervalSince1970)), lasts]
        }
        return [event.title ?? "", event.isAllDay ? "day" : "time", event.location ?? "", event.status == .canceled ? "cancelled" : ""] + when
    }

    private static func day(_ parts: DateComponents) -> String {
        [parts.year, parts.month, parts.day, parts.hour, parts.minute].map { $0.map(String.init) ?? "" }.joined(separator: "-")
    }

    private static func words(_ event: EKEvent, series: Bool) -> String {
        let location = line(event.location)
        return quoted(line(event.title), or: "an untitled event") + (series ? ", repeating, next " : ", ") + shown(event.startDate, allDay: event.isAllDay)
            + (event.isAllDay ? ", all day" : "") + (location.isEmpty ? "" : ", at " + location) + (event.status == .canceled ? ", cancelled" : "")
    }

    @concurrent static func reminders(held: Held?, at now: Date) async throws -> Reading? {
        let store = EKEventStore()
        guard !store.calendars(for: .reminder).isEmpty else { return nil }
        let answered = ScopedWaiter(), answer = Mutex<Reading?>(nil)
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        store.fetchReminders(matching: predicate) { found in
            let reading = found.map { reminders(among: $0, in: store, held: held, at: now) }
            answer.withLock { $0 = reading }
            answered.resume()
        }
        await answered.park()
        try Task.checkCancellation()
        guard let reading = answer.withLock({ $0 }) else {
            throw PersistenceCoreError.ioFailure("Reminders gave no answer.")
        }
        return reading
    }

    private static func reminders(among found: [EKReminder], in store: EKEventStore, held: Held?, at now: Date) -> Reading {
        let items = found.map { reminder in
            let due = LocalPIMConnectorActions.reminderDue(reminder)
            return Item(id: reminder.calendarItemIdentifier,
                digest: version(reminder), words: words(reminder, due: due),
                outside: reminder.calendar.type != .local, place: reminder.calendar.calendarIdentifier)
        }
        let present = Set(items.map(\.id)), known = Set(store.calendars(for: .reminder).map(\.calendarIdentifier))
        var departed: [String: Departure] = [:]
        for (id, mark) in held?.marks ?? [:] where !present.contains(id) {
            guard let place = mark.place, known.contains(place) else { departed[id] = .unknown; continue }
            guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else { departed[id] = .removed; continue }
            departed[id] = reminder.isCompleted ? .done : .unknown
        }
        return Reading(items: items, departed: departed, at: now)
    }

    private static func words(_ reminder: EKReminder, due: LocalPIMConnectorActions.Time?) -> String {
        quoted(line(reminder.title), or: "an untitled reminder")
            + (due.map { ", due " + shown($0.at, allDay: $0.allDay) } ?? "")
    }
}
