import MacNerves
import NativeAgentCore
import Foundation
import PersistenceCore
// Blueprint: | `AppConnectorActionPlatform.swift` | Perform platform effects for connector actions |

public struct AppConnectorActionPlatform: ConnectorActionPlatform {
    let dataRoot: URL
    private let macAssistant: any MacAssistantStatusClient
    private let notification: @Sendable (NativeAgentNotificationDefaults.Note, Turn) async -> [String: JSONValue]

    public init(dataRoot: URL,
                macAssistant: any MacAssistantStatusClient,
                notification: @escaping @Sendable (NativeAgentNotificationDefaults.Note, Turn) async -> [String: JSONValue]) {
        self.dataRoot = dataRoot
        self.macAssistant = macAssistant
        self.notification = notification
    }

    public func spotlight(input: [String: JSONValue], turn: Turn) async throws -> MacControlResult {
        let impl = makeMacControl(
            policyProvider: TrustCenterMacControlPolicyProvider(),
            auditDataRoot: dataRoot
        )
        return try await impl.dispatch(action: "spotlight", body: input, turn: turn, context: .init(dataRoot: dataRoot))
    }

    public func postMessage(_ note: NativeAgentNotificationDefaults.Note, turn: Turn) async -> [String: JSONValue] {
        await notification(note, turn)
    }

    public func macAssistantStatusClient() -> any MacAssistantStatusClient {
        macAssistant
    }
}
