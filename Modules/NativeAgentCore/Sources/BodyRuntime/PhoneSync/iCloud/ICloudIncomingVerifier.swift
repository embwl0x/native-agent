import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ICloudIncomingVerifier.swift` | One phone message checked against the pairing secret it must be signed with |

actor ICloudIncomingVerifier {
    func verifies(_ message: BridgeMessage) throws -> Bool {
        try message.verifySignature(secret: PairingSecret.requireExistingSecret())
    }

    func rejection(_ message: BridgeMessage) throws -> String? {
        guard try verifies(message) else { return "signature_invalid" }
        let age = -message.timestamp.timeIntervalSinceNow
        switch message.metadata?["kind"] ?? "" {
        case PhonePlaceEvent.messageKind where age > 24 * 60 * 60 || age < -15 * 60,
             KnownWord.messageKind where age < -15 * 60:
            return "stale_timestamp"
        default: return nil
        }
    }
}
