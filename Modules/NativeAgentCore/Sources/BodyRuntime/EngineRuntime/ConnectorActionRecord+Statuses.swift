import Foundation
import PersistenceCore
// Blueprint: | `ConnectorActionRecord+Statuses.swift` | Check and project connector dispatch status |

extension ConnectorActionRecord {
    public static func checkedStatuses(root: URL, platform: AppConnectorStatusPlatform) async throws -> [String: String] {
        let connectors = try await ConnectorReadiness.readConnectorRecords(
            root: root, platform: platform
        )
        let ready: Set<String> = ["active", "ready", "ok", "healthy", "connected"]
        return Dictionary(uniqueKeysWithValues: records(connectors: connectors).map { action in
            let status = action.connectorStatus ?? "needs_setup"
            let capabilityStatus = action.enabled == true
                ? (ready.contains(status) ? "active" : status) : "needs_setup"
            return (action.id, capabilityStatus)
        })
    }
}
