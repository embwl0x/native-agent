import SenseCore
import Foundation
@unsafe @preconcurrency import EventKit
import NativeAgentCore
import PersistenceCore
// Blueprint: | `LocalPIMStore.swift` | `LocalPIMStore`: main-actor mutations, queue-confined reads and nonisolated callbacks |

public enum LocalPIMCalendarAccess { case read, write }

@MainActor
final class LocalPIMStore {
    private let store = EKEventStore()

    static func authorizationState(for entity: EKEntityType) -> String {
        LocalPIMConnectorActions.authorizationState(EKEventStore.authorizationStatus(for: entity))
    }

    static var calendarIsWriteOnly: Bool {
        EKEventStore.authorizationStatus(for: .event) == .writeOnly
    }

    func requestCalendarAccess(_ intent: LocalPIMCalendarAccess) async throws -> Bool {
        switch intent {
        case .read: return LocalPIMConnectorActions.authorizationAllowsRead(EKEventStore.authorizationStatus(for: .event))
        case .write: return LocalPIMConnectorActions.calendarAuthorizationAction(for: EKEventStore.authorizationStatus(for: .event), intent: .write) == .ready
        }
    }

    func requestReminderAccess() async throws -> Bool {
        LocalPIMConnectorActions.authorizationAllowsRead(EKEventStore.authorizationStatus(for: .reminder))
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

    func event(withIdentifier id: String) -> EKEvent? {
        store.event(withIdentifier: id)
    }

    func occurrence(of event: EKEvent, expectedStart: Date?) async throws -> EKEvent? {
        let needsOccurrenceLookup = event.hasRecurrenceRules || event.isDetached
        guard let expectedStart else { return needsOccurrenceLookup ? nil : event }
        guard needsOccurrenceLookup else {
            return Self.startMatches(event.startDate, expectedStart) ? event : nil
        }
        try Task.checkCancellation()
        let calendar: EKCalendar = event.calendar
        let read = Task.detached(priority: .userInitiated) { [store, id = event.eventIdentifier] () throws -> EKEvent? in
            try Task.checkCancellation()
            let predicate = store.predicateForEvents(withStart: expectedStart.addingTimeInterval(-1),
                end: expectedStart.addingTimeInterval(1), calendars: [calendar])
            return store.events(matching: predicate).first { occurrence in
                occurrence.eventIdentifier == id && Self.startMatches(occurrence.startDate, expectedStart)
            }
        }
        return try await withTaskCancellationHandler {
            let occurrence = try await settle { try await read.value }
            try Task.checkCancellation()
            return occurrence
        } onCancel: { read.cancel() }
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
    func save(_ event: EKEvent) throws {
        try Task.checkCancellation()
        try store.save(event, span: .thisEvent, commit: true)
    }
    func save(_ reminder: EKReminder) throws {
        try Task.checkCancellation()
        try store.save(reminder, commit: true)
    }
    func remove(_ event: EKEvent) throws {
        try Task.checkCancellation()
        try store.remove(event, span: .thisEvent, commit: true)
    }
    func remove(_ reminder: EKReminder) throws {
        try Task.checkCancellation()
        try store.remove(reminder, commit: true)
    }

    func fetchReminders(in calendars: [EKCalendar]?, incompleteOnly: Bool,
                        completion: @escaping @Sendable ([EKReminder]?) -> Void) {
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
        let available = store.calendars(for: .event)
        let calendars = available.filter { calendar in
            (calendarIDs == nil || calendarIDs!.contains(calendar.calendarIdentifier))
                && (calendarMatches == nil || calendarMatches!(calendar.title))
        }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: calendars)
        return read(store.events(matching: predicate), calendars.map(\.calendarIdentifier))
    }
}
