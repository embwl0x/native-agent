import Foundation
import NativeAgentShared
// Blueprint: | `FaceActOutcome+Phone.swift` | Phone action failure with dispatch effect evidence |

extension FaceActOutcome {
    /// Pre-dispatch refusals have no effects; a terminal response must carry its owner's effect evidence.
    static func phoneFailure(_ error: any Error) -> Self {
        guard let sync = error as? SyncError else { return .interrupted(error) }
        let effects: FaceEffects
        switch sync {
        case .notSetup, .notSigned, .busy, .sendFailed: effects = .none
        case .macRejected, .unsupported, .responseUnconfirmed, .persistence, .approvalRequired: return .interrupted(error)
        }
        return .init(failure: .init(code: "phone_action_refused", message: sync.localizedDescription, cause: nil, effects: effects), effects: effects)
    }
}
