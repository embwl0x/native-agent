import Foundation
import NativeAgentCore
import MindCore
// Blueprint: | `Turn+Agents.swift` | `Turn` parts agent conversations own: the user's own send and a user-approved host act |

private enum UserInitiatedSendPart: NativeAgentCore.TurnPart { static let unset: UserInitiatedSend? = nil }
private enum UserApprovedHostPart: NativeAgentCore.TurnPart { static let unset: Bool = false }

extension Turn {
    public var userInitiatedSend: UserInitiatedSend? {
        get { self[UserInitiatedSendPart.self] }
        set { self[UserInitiatedSendPart.self] = newValue }
    }
    public var askedByUser: Bool {
        userInitiatedSend != nil || (envelope != nil && envelope?.agent == nil && originPrincipal == "person")
    }
    package var userApprovedHost: Bool {
        get { self[UserApprovedHostPart.self] }
        set { self[UserApprovedHostPart.self] = newValue }
    }
}
