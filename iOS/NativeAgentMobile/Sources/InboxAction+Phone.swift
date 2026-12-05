import Foundation
import NativeAgentShared
// Blueprint: | `InboxAction+Phone.swift` | Signed phone Inbox action identity and stamping |

extension InboxAction {
    static func make(action: String, payload: [String: String]) -> InboxAction {
        InboxAction(
            msgId: UUID().uuidString,
            clientId: "ios",
            action: action,
            payload: payload,
            createdAt: NativeTimestampFormat.plainZulu(Date()),
            protocolVersion: 2,
            transactionId: UUID().uuidString,
            signature: nil
        )
    }
}
