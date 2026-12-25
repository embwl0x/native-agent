import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AppConnectorStatusPlatform.swift` | Read Mac-specific connector status and grants |

public struct AppConnectorStatusPlatform: Sendable {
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
