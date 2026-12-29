import SenseCore
import Foundation
@unsafe @preconcurrency import EventKit
import NativeAgentCore
import PersistenceCore
// Blueprint: | `LocalPIMStore.swift` | `LocalPIMStore`: main-actor mutations, queue-confined reads and nonisolated callbacks |

@MainActor
final class LocalPIMStore {
    private let store: EKEventStore

    init(_ store: EKEventStore = EKEventStore()) {
        self.store = store
    }

    func calendars(for entity: EKEntityType) -> [EKCalendar] {
        store.calendars(for: entity)
    }

    var defaultCalendarForNewEvents: EKCalendar? {
        store.defaultCalendarForNewEvents
    }

    func defaultCalendarForNewReminders() -> EKCalendar? {
        store.defaultCalendarForNewReminders()
    }

    @concurrent nonisolated static func occurrence(id: String, expectedStart: Date?) async throws
        -> sending (store: EKEventStore, event: EKEvent?)? {
        let store = EKEventStore()
        guard let event = store.event(withIdentifier: id) else { return nil }
        let needsOccurrenceLookup = event.hasRecurrenceRules || event.isDetached
        guard let expectedStart else { return (store, needsOccurrenceLookup ? nil : event) }
        guard needsOccurrenceLookup else {
            return (store, startMatches(event.startDate, expectedStart) ? event : nil)
        }
        try Task.checkCancellation()
        let calendar: EKCalendar = event.calendar
        let identifier = event.eventIdentifier
        let predicate = store.predicateForEvents(withStart: expectedStart.addingTimeInterval(-1),
            end: expectedStart.addingTimeInterval(1), calendars: [calendar])
        let occurrence = store.events(matching: predicate).first {
            $0.eventIdentifier == identifier && startMatches($0.startDate, expectedStart)
        }
        try Task.checkCancellation()
        return (store, occurrence)
    }

    nonisolated static func startMatches(_ start: Date?, _ expectedStart: Date) -> Bool {
        guard let start else { return false }
        return abs(start.timeIntervalSince(expectedStart)) < 1
    }

    func reminder(withIdentifier id: String) -> EKReminder? {
        store.calendarItem(withIdentifier: id) as? EKReminder
    }

    func makeEvent() -> EKEvent { EKEvent(eventStore: store) }
    func makeReminder() -> EKReminder { EKReminder(eventStore: store) }
    func makeReminderCalendar(in calendar: EKCalendar) -> EKCalendar {
        let list = EKCalendar(for: .reminder, eventStore: store)
        list.source = calendar.source
        return list
    }
    func save(_ calendar: EKCalendar) throws {
        try Task.checkCancellation()
        try store.saveCalendar(calendar, commit: true)
    }
    func save(_ event: EKEvent, consequences: ActConsequences?) throws {
        try Task.checkCancellation()
        try store.save(event, span: .thisEvent, commit: true)
        for version in GrantedSenses.versions(event) {
            consequences?.made(.init("calendar", object: GrantedSenses.identity(event), version: version))
        }
    }
    func save(_ reminder: EKReminder, consequences: ActConsequences?) throws {
        try Task.checkCancellation()
        try store.save(reminder, commit: true)
        consequences?.made(.init("reminders", object: reminder.calendarItemIdentifier, version: GrantedSenses.version(reminder)))
    }
    func remove(_ event: EKEvent, consequences: ActConsequences?) throws {
        try Task.checkCancellation()
        let id = GrantedSenses.identity(event)
        try store.remove(event, span: .thisEvent, commit: true)
        consequences?.made(.init("calendar", object: id, version: "gone"))
    }
    func remove(_ reminder: EKReminder, consequences: ActConsequences?) throws {
        try Task.checkCancellation()
        let id: String = reminder.calendarItemIdentifier
        try store.remove(reminder, commit: true)
        consequences?.made(.init("reminders", object: id, version: "gone"))
    }

    func fetchReminders(in calendars: [EKCalendar]?, incompleteOnly: Bool,
                        completion: @escaping @Sendable ([EKReminder]?) -> Void) {
        if calendars?.isEmpty == true { completion([]); return }
        let predicate = incompleteOnly
            ? store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: calendars)
            : store.predicateForReminders(in: calendars)
        store.fetchReminders(matching: predicate, completion: Self.reminderCompletion(completion))
    }

    nonisolated private static func reminderCompletion(
        _ completion: @escaping @Sendable ([EKReminder]?) -> Void
    ) -> ([EKReminder]?) -> Void {
        { reminders in completion(reminders) }
    }

    nonisolated static func withEvents<Result: Sendable>(
        start: Date, end: Date, calendarIDs: [String]?, calendarMatches: (@Sendable (String) -> Bool)?,
        read: @Sendable ([EKEvent], [String]) -> Result
    ) -> Result {
        let store = EKEventStore()
        let ids = calendarIDs.map { Set($0) }
        let calendars = store.calendars(for: .event).filter { calendar in
            (ids?.contains(calendar.calendarIdentifier) ?? true) && (calendarMatches?(calendar.title) ?? true)
        }
        guard !calendars.isEmpty else { return read([], []) }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: calendars)
        return read(store.events(matching: predicate), calendars.map(\.calendarIdentifier))
    }
}
