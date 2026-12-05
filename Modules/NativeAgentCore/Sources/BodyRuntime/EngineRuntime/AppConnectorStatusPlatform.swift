@unsafe @preconcurrency import EventKit
import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AppConnectorStatusPlatform.swift` | Read Mac-specific connector status and grants |

public struct AppConnectorStatusPlatform: Sendable {
    public func calendarEventKitReadState() -> String {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:
            return "ready"
        case .notDetermined:
            return "probe_needed"
        case .writeOnly, .denied, .restricted:
            return "needs_permission"
        @unknown default:
            return "unknown"
        }
    }

    private let subject: @Sendable () -> String
    let chooseSharedFolder: (@MainActor @Sendable (UUID?) async throws -> (name: String, path: String, writable: Bool)?)?
    let closeGrokSecureSetup: (@MainActor @Sendable (String) async throws -> Void)?
    let showProviderSetup: (@MainActor @Sendable (ProviderInfo, URL) async throws -> Void)?
    public init(subject: @escaping @Sendable () -> String,
                chooseSharedFolder: (@MainActor @Sendable (UUID?) async throws -> (name: String, path: String, writable: Bool)?)? = nil,
                closeGrokSecureSetup: (@MainActor @Sendable (String) async throws -> Void)? = nil,
                showProviderSetup: (@MainActor @Sendable (ProviderInfo, URL) async throws -> Void)? = nil) {
        self.subject = subject
        self.chooseSharedFolder = chooseSharedFolder
        self.closeGrokSecureSetup = closeGrokSecureSetup
        self.showProviderSetup = showProviderSetup
    }
    public var agentSubject: String { subject() }

    public var isPublicReleaseBundle: Bool { InstallPaths.isPublicReleaseBundle }
}
