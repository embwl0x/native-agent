import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
// Blueprint: | `InlineInteractionPlatformPort.swift` | `InlineInteractionPlatformPort`; Platform effects, resolver authority. |

public typealias PermissionStep = (answered: Set<String>, pane: String?)

@MainActor
public protocol InlineInteractionPlatformPort: Sendable {
    func startLocalTurn(_ prompt: String, sessionID: String, hideUserBubble: Bool, turn: Turn, inHand: InHand?) async throws -> Bool
    func mailReadiness(check: Bool) async -> (status: String, word: String, next: String?)
    func chromeConnectionStatus() async throws -> (enabled: Bool, connected: Bool)
    var chromeSteps: String { get }
    func connectorRecords() async throws -> [InlineInteractionConnectorStatus]
    func providers() async throws -> [InlineInteractionProviderStatus]
    var canPresentPermissions: Bool { get }
    func permissionChanges() -> AsyncStream<Void>
    func openInteractionCards() async throws -> [(id: String, sessionID: String)]
    func askMacOSForCard(_ ids: [String], mode: InlineInteraction.AccessMode?, passed: Set<String>, setup: Bool) async throws -> PermissionStep
    func writeInteractionSnapshots() async
    func refreshInteractionInbox() async
    func interactionControls() -> (any InlineInteractionControlPort)?
}

@MainActor
public protocol InlineInteractionControlPort {
    var screenCaptureEnabled: Bool { get }
    var chromeControlEnabled: Bool { get }
    var fullMacGrantIsActive: Bool { get }
    func enableChromeControl() async throws
    func setUpChromeControl(turn: Turn) async -> String?
    func saveConnectorCredentials(connector: String, values: [String: String], dataRoot: URL) async -> (error: String?, note: String?)
    func openProviderEntry(provider: String, dataRoot: URL) async throws
    func grantMacControlCategories(_ categories: [String], dataRoot: URL, logTag: String) async throws
    func grantCapabilityFlag(policyKey: String, dataRoot: URL, logTag: String) async throws
    func saveProviderGroupSelection(group: ProviderSurfaceGroup, providerID: String?, model: String) async throws
}

public typealias InlineInteractionConnectorStatus = (
    id: String, authState: String?, healthStatus: String?
)

public typealias InlineInteractionProviderStatus = (
    providerID: String, displayName: String, authState: String, eligible: Bool,
    defaultModel: String?, firstModel: String?
)
