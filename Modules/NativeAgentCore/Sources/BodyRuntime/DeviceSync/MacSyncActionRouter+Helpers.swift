import Foundation
import NativeAgentCore
// Blueprint: | `MacSyncActionRouter+Helpers.swift` | `MacSyncActionRouter`: `helpersAction` |

extension MacSyncActionRouter {
    func helpersAction(_ action: InboxAction) async throws -> [String: String] {
        try await sync.owner.deviceAgentThreadAction(action: action.action, payload: action.payload, device: action.clientId)
    }
}
