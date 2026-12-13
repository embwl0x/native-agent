import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import MindCore
// Blueprint: | `NativeAgentEngine+ConnectorDispatch.swift` | `NativeAgentEngine.withPartDoor`; Checked connector reads and rooted gated execution |

extension NativeAgentEngine {
    public func runConnectorAction(id: String, dryRun: Bool, input: [String: JSONValue] = [:],
        origin: String, platform: any ConnectorActionPlatform) async throws -> ConnectorActionReceipt {
        try await withPartDoor(envelope: .personOnMac(origin)) { _ in
            try await ConnectorActions(platform: platform).runConnectorAction(
                id: id, dryRun: dryRun, input: input, dataRoot: self.dataRoot)
        }
    }
}
