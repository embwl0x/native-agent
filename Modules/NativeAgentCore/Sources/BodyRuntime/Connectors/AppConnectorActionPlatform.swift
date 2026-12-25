import MacNerves
import NativeAgentCore
import Foundation
import PersistenceCore
// Blueprint: | `AppConnectorActionPlatform.swift` | Perform platform effects for connector actions |

public struct AppConnectorActionPlatform: ConnectorActionPlatform {
    let dataRoot: URL
    private let notification: @Sendable (NotificationDefaults.Note, Turn) async throws -> [String: JSONValue]

    public init(dataRoot: URL,
                notification: @escaping @Sendable (NotificationDefaults.Note, Turn) async throws -> [String: JSONValue]) {
        self.dataRoot = dataRoot
        self.notification = notification
    }

    public func spotlight(input: [String: JSONValue], turn: Turn) async throws -> MacControlResult {
        let impl = makeMacControl(
            policyProvider: TrustCenterMacControlPolicyProvider(),
            auditDataRoot: dataRoot
        )
        return try await impl.dispatch(action: "spotlight", body: input, turn: turn, context: .init(dataRoot: dataRoot))
    }

    public func postMessage(_ note: NotificationDefaults.Note, turn: Turn) async throws -> [String: JSONValue] {
        try await notification(note, turn)
    }
}
