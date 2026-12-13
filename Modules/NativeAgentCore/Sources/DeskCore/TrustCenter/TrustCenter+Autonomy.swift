import Foundation
import NativeAgentCore
// Blueprint: | `TrustCenter+Autonomy.swift` | `agentOwnsLevers(turn:)`: whether the agent holds its own levers for this turn |

extension TrustCenter {
    public func agentOwnsLevers(turn: Turn?) async throws -> Bool {
        PermissionLaw.agentOwnsLevers(posture: PermissionLaw.posture(try await loadTrustPolicyChecked()), turn: turn)
    }
}
