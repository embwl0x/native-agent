import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ICloudIncomingVerifier.swift` | Checked pairing-secret and signed inbound control verification. |

actor ICloudIncomingVerifier {
    func classify(_ message: BridgeMessage) throws -> (ICloudIncomingMessageDisposition, Data) {
        let key = try PairingSecret.loadOrGenerateSecret()
        return (ICloudIncomingMessageDisposition.classify(message, secret: key, now: Date()), key)
    }
    func admitsControl(_ message: BridgeMessage) -> Bool {
        guard let key = try? PairingSecret.loadOrGenerateSecret() else { return false }
        if message.metadata?["kind"] == PhoneRequestResult.messageKind {
            return ICloudIncomingMessageDisposition.classify(message, secret: key, now: Date()) == .deliver
        }
        if message.metadata?["kind"] != "icloud_action",
           UserMessageIntentSignals.isControlHandoff(message.text),
           let session = message.sessionID?.trimmingCharacters(in: .whitespacesAndNewlines),
           NativeAgentChatSessionID.normalizedPathComponent(session) != nil,
           case .deliver = ICloudIncomingMessageDisposition.classify(message, secret: key, now: Date()) {
            return true
        }
        return iCloudBridge.isAuthenticatedControlAction(message, secret: key)
    }
}
