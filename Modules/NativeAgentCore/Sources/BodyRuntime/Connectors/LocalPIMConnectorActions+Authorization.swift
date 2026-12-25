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

    public static func authorizationAllowsRead(_ status: EKAuthorizationStatus) -> Bool {
        EventKitAuthorization(status) == .granted
    }

    public nonisolated static func currentCalendarAuthorizationStatus() -> String {
        currentEventKitAuthorization(for: .event).rawValue
    }

    public nonisolated static func currentReminderAuthorizationStatus() -> String {
        currentEventKitAuthorization(for: .reminder).rawValue
    }

    public static func requestCalendarAccess() async throws -> String {
        let access = currentEventKitAuthorization(for: .event)
        if access == .notDetermined || access == .limited { _ = try await EKEventStore().requestFullAccessToEvents() }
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
        switch currentEventKitAuthorization(for: .event) {
        case .granted, .limited: return true
        case .notDetermined: return try await store.requestWriteOnlyAccessToEvents()
        case .denied, .restricted, .unknown: return false
        }
    }
}
