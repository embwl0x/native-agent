import DeskCore
@unsafe @preconcurrency import EventKit
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `QueueSourceTime.swift` | Resolve an exact Calendar occurrence or Reminder under the current grants, keeping a missing reading distinct from a lost source |

enum QueueSourceTime {
    typealias Source = DeskStep.SourceTime
    typealias Binding = (source: Source, date: Date)

    @concurrent static func bind(_ request: Source.Request, field: String, dataRoot: URL) async throws -> Binding {
        func refuse(_ words: String) -> ToolFailureError {
            ToolFailureError(words, argumentPath: "$." + field, effects: .none, code: "invalid_input")
        }
        guard allowed(request.edge, root: dataRoot) else { throw refuse("I can't read that source on this Mac.") }
        let store = EKEventStore()
        let item: EKCalendarItem
        let occurrence: String?
        if request.edge == .due {
            guard let reminder = store.calendarItem(withIdentifier: request.id) as? EKReminder,
                  let due = LocalPIMConnectorActions.reminderDue(reminder) else {
                throw refuse("I need the exact id of a Reminder with a due date.")
            }
            if reminder.hasRecurrenceRules, request.occurrence == nil {
                throw refuse("For a repeating Reminder, give its due_at as occurrence.")
            }
            if let expected = request.occurrence, !LocalPIMStore.startMatches(due.at, expected) {
                throw refuse("That due_at no longer matches this Reminder.")
            }
            item = reminder
            occurrence = reminder.hasRecurrenceRules ? stamp(due.at, day: due.allDay) : nil
        } else {
            let event: EKEvent
            if let expected = request.occurrence {
                let matches = events(store, around: expected, calendars: nil, span: 1).filter {
                    $0.eventIdentifier == request.id && LocalPIMStore.startMatches($0.startDate, expected)
                }
                guard matches.count == 1, let found = matches.first else {
                    throw refuse("I need one event matching that id and start_at.")
                }
                event = found
            } else {
                guard let found = store.event(withIdentifier: request.id) else { throw refuse("I can't find that event id.") }
                guard !found.hasRecurrenceRules && !found.isDetached else {
                    throw refuse("For a repeating event, give its start_at as occurrence.")
                }
                event = found
            }
            item = event
            if event.hasRecurrenceRules || event.isDetached {
                guard let original = event.occurrenceDate else { throw refuse("Calendar didn't identify the original occurrence.") }
                occurrence = stamp(original, day: event.isAllDay)
            } else { occurrence = nil }
        }
        guard let calendar = item.calendar?.calendarIdentifier else { throw refuse("I can't read the calendar for that item.") }
        let source = Source(request, occurrence: occurrence, external: item.calendarItemExternalIdentifier,
                            calendar: calendar, title: "", day: nil, saved: Date())
        guard case .known(let binding) = read(item, source: source), allowed(request.edge, root: dataRoot) else {
            throw refuse("I need an active event or open Reminder and a time within the calendar range.")
        }
        return binding
    }

    static func allowed(_ edge: Source.Edge, root: URL) -> Bool {
        GrantedSenses.gate(.init(source: edge == .due ? .reminders : .calendar), dataRoot: root) == .open
    }

    private static func stamp(_ date: Date, day: Bool) -> String {
        day ? DeskClock.dayStamp(date) : DeskClock.nowISO(date)
    }

    enum Reading {
        case known(Binding)
        case lost(String)
        case unknown
    }

    private static func read(_ item: EKCalendarItem, source: Source) -> Reading {
        guard let calendar = item.calendar?.calendarIdentifier else { return .unknown }
        let base: Date, allDay: Bool, title: String
        if let reminder = item as? EKReminder {
            guard !reminder.isCompleted else { return .lost("was completed") }
            guard reminder.dueDateComponents != nil else { return .lost("has no due date now") }
            guard let due = LocalPIMConnectorActions.reminderDue(reminder) else { return .unknown }
            (base, allDay, title) = (due.at, due.allDay, PIMReminder.title(reminder))
        } else if let event = item as? EKEvent {
            guard event.status != .canceled else { return .lost("was canceled") }
            allDay = event.isAllDay
            title = PIMEvent.title(event)
            if source.edge == .end {
                guard let end = event.endDate, let finish = allDay ? PIMEvent.exclusiveEnd(end) : end else { return .unknown }
                base = finish
            } else {
                guard let start = event.startDate else { return .unknown }
                base = start
            }
        } else { return .unknown }
        var updated = source
        updated.calendar = calendar
        updated.title = String(title.prefix(80))
        updated.day = allDay ? DeskClock.dayStamp(base) : nil
        updated.stale = false
        let start = allDay ? Calendar.current.startOfDay(for: base) : base
        guard let date = updated.time(from: start) else { return .unknown }
        return .known((updated, Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))))
    }

    private static func events(_ store: EKEventStore, around date: Date, calendars: [EKCalendar]?, span: Double) -> [EKEvent] {
        let predicate = store.predicateForEvents(withStart: date.addingTimeInterval(-span * 86_400),
            end: date.addingTimeInterval(span * 86_400), calendars: calendars)
        return store.events(matching: predicate)
    }

    static func lookup(_ source: Source, previous: Date, store: EKEventStore) -> Reading {
        let reminder = source.edge == .due
        let calendars = store.calendars(for: reminder ? .reminder : .event)
        guard let calendar = calendars.first(where: { $0.calendarIdentifier == source.calendar }) else { return .unknown }
        func absent() -> Reading {
            guard store.calendar(withIdentifier: source.calendar) != nil else { return .unknown }
            if let key = source.external, !store.calendarItems(withExternalIdentifier: key).isEmpty { return .unknown }
            return .lost("was removed")
        }
        if reminder {
            guard let item = store.calendarItem(withIdentifier: source.id) else { return absent() }
            guard item is EKReminder else { return .unknown }
            return read(item, source: source)
        }
        let first = store.event(withIdentifier: source.id)
        guard let occurrence = source.occurrence else {
            guard let first else { return absent() }
            guard !first.hasRecurrenceRules, !first.isDetached else { return .unknown }
            return read(first, source: source)
        }
        let day = occurrence.count == 10
        guard let original = day ? DeskClock.parseDay(occurrence) : DeskClock.parseISO(occurrence) else { return .unknown }
        func matches(_ event: EKEvent) -> Bool {
            guard event.hasRecurrenceRules || event.isDetached, let date = event.occurrenceDate,
                  stamp(date, day: day) == occurrence else { return false }
            if event.eventIdentifier == source.id { return true }
            guard event.isDetached, let external = source.external, !external.isEmpty else { return false }
            return event.calendarItemExternalIdentifier == external
        }
        let last = previous.addingTimeInterval(-Double(source.minutes) * 60)
        let centers = abs(last.timeIntervalSince(original)) > 729 * 86_400 ? [last, original] : [last]
        for center in centers {
            let near = events(store, around: center, calendars: [calendar], span: 2).filter(matches)
            let found = near.isEmpty ? events(store, around: center, calendars: [calendar], span: 729).filter(matches) : near
            if found.count > 1 { return .unknown }
            if let event = found.first { return read(event, source: source) }
        }
        if let first {
            if matches(first) { return read(first, source: source) }
            return .unknown
        }
        return absent()
    }

    @concurrent static func reconcile(_ items: [DeskItem], releasing: Bool = false, dataRoot: URL) async throws -> Bool {
        let pending = items.filter { MyQueue.carries($0) && $0.step?.pendingSources.isEmpty == false }
        guard !pending.isEmpty else { return false }
        let store = EKEventStore()
        var changes: [(DeskItem, DeskStep)] = []
        for item in pending {
            try Task.checkCancellation()
            guard var step = item.step else { continue }
            for (index, held) in step.pendingSources {
                var source = held
                guard let previous = step.causalWait?.trigger.choices[index].time ?? step.followedTime else { continue }
                var date = previous
                let result = allowed(source.edge, root: dataRoot) ? lookup(source, previous: previous, store: store) : .unknown
                let now = Date()
                switch allowed(source.edge, root: dataRoot) ? result : .unknown {
                case .known(let binding):
                    if binding.source != source || binding.date != previous {
                        (source, date) = binding
                        source.saved = now
                    }
                case .unknown:
                    source.stale = true
                    if let day = source.day, let midnight = DeskClock.parseDay(day), let local = source.time(from: midnight) { date = local }
                case .lost(let reason):
                    source.stale = false
                    source.lost = reason
                    date = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
                }
                source.released = source.lost != nil || releasing && date == previous && date == item.step?.followedTime && date <= now
                step.resolve(source, at: date, index: index)
            }
            if step != item.step { changes.append((item, step)) }
        }
        try await MyQueue.reviseTimes(changes, store: DeskStore(dataRoot: dataRoot))
        return !changes.isEmpty
    }
}
