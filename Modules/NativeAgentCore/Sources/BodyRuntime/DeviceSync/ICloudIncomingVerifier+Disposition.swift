import Foundation
import NativeAgentShared
// Blueprint: | `ICloudIncomingVerifier+Disposition.swift` | Signed phone-message disposition and timestamp classification. |

enum ICloudIncomingMessageDisposition: Equatable, Sendable {
    case deliver
    case permanentlyRejected(reason: String)

    static func classify(_ message: BridgeMessage, secret: Data, now: Date) -> ICloudIncomingMessageDisposition {
        guard message.sender == "ios" else {
            return .permanentlyRejected(reason: "sender_invalid")
        }
        guard message.signature != nil, message.verifySignature(secret: secret) else {
            return .permanentlyRejected(reason: "signature_invalid")
        }
        let age = now.timeIntervalSince(message.timestamp)
        // A request expires so it is never acted on late; a sense reading is a dated fact, true at its own time however late it lands.
        let expires = message.metadata?["kind"] != PhoneSenseEvent.messageKind
        guard age >= -15 * 60, !expires || age <= 24 * 60 * 60 else {
            return .permanentlyRejected(reason: "stale_timestamp")
        }
        return .deliver
    }
}
