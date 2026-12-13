import Foundation
@unsafe @preconcurrency import EventKit
import PersistenceCore
// Blueprint: | `LocalPIMConnectorActions+Authorization.swift` | EventKit read/write grants, permission prompts and wizard status |

extension LocalPIMConnectorActions {
    public enum EventKitAuthorization: String, Sendable {
        case granted
        case limited
        case denied
        case restricted
        case notDetermined = "not_determined"
        case unknown

        nonisolated init(_ status: EKAuthorizationStatus) {
            self = switch status {
            case .fullAccess: .granted
            case .writeOnly: .limited
            case .denied: .denied
            case .restricted: .restricted
            case .notDetermined: .notDetermined
            @unknown default: .unknown
            }
        }

        nonisolated var readState: String {
            switch self {
            case .granted: "ready"
            case .notDetermined: "probe_needed"
            case .limited, .denied, .restricted: "needs_permission"
            case .unknown: "unknown"
            }
        }
    }

    public enum CalendarAuthorizationAction: Equatable {
        case ready
        case requestFull
        case requestWriteOnly
        case unavailable
    }

    public static func calendarAuthorizationAction(
        for status: EKAuthorizationStatus,
        intent: LocalPIMCalendarAccess
    ) -> CalendarAuthorizationAction {
        switch (intent, EventKitAuthorization(status)) {
        case (_, .granted), (.write, .limited): .ready
        case (.read, .notDetermined), (.read, .limited): .requestFull
        case (.write, .notDetermined): .requestWriteOnly
        case (_, .denied), (_, .restricted), (_, .unknown): .unavailable
        }
    }

    public static func authorizationAllowsRead(_ status: EKAuthorizationStatus) -> Bool {
        EventKitAuthorization(status) == .granted
    }

    public static func authorizationState(_ status: EKAuthorizationStatus) -> String {
        EventKitAuthorization(status).readState
    }


    public nonisolated static func currentCalendarAuthorizationStatus() -> String {
        currentEventKitAuthorization(for: .event).rawValue
    }

    public nonisolated static func currentReminderAuthorizationStatus() -> String {
        currentEventKitAuthorization(for: .reminder).rawValue
    }

    public static func requestCalendarAccess() async throws -> String {
        let store = EKEventStore()
        _ = try await requestCalendarReadAccess(store: store)
        return currentCalendarAuthorizationStatus()
    }

    public static func requestReminderAccess() async throws -> String {
        let store = EKEventStore()
        if currentEventKitAuthorization(for: .reminder) == .notDetermined { _ = try await store.requestFullAccessToReminders() }
        return currentReminderAuthorizationStatus()
    }

    nonisolated static func currentEventKitAuthorization(for entity: EKEntityType) -> EventKitAuthorization {
        EventKitAuthorization(EKEventStore.authorizationStatus(for: entity))
    }

    public static func requestCalendarWriteAccessIfNeeded(store: EKEventStore) async throws -> Bool {
        let status = EKEventStore.authorizationStatus(for: .event)
        switch calendarAuthorizationAction(for: status, intent: .write) {
        case .ready:
            return true
        case .requestWriteOnly:
            return try await store.requestWriteOnlyAccessToEvents()
        case .requestFull, .unavailable:
            return false
        }
    }

    public static func requestCalendarReadAccess(store: EKEventStore) async throws -> Bool {
        let status = EKEventStore.authorizationStatus(for: .event)
        switch calendarAuthorizationAction(for: status, intent: .read) {
        case .ready:
            return true
        case .requestFull:
            return try await store.requestFullAccessToEvents()
        case .requestWriteOnly, .unavailable:
            return false
        }
    }

}
