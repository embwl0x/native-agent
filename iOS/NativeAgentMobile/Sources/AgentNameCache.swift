import Foundation
import NativeAgentShared
// Blueprint: | `AgentNameCache.swift` | Pairing-bound lookup and storage of the display name |

/// Retain agent name only for its pairing fingerprint, never the secret; a changed pairing must not show another agent's name.
enum AgentNameCache {
    private static let nameKey = SharedChatInbox.identityNameKey
    private static let pairingKey = SharedChatInbox.identityPairingKey

    static func fingerprint(_ secret: Data?) -> String? {
        BridgeMessage.pairingFingerprint(secret)
    }

    static func remember(_ name: String, pairing secret: Data?, defaults: UserDefaults? = SharedChatInbox.identityDefaults) {
        guard let fingerprint = fingerprint(secret), let defaults else { return }
        defaults.set(name, forKey: nameKey)
        defaults.set(fingerprint, forKey: pairingKey)
        CommunicationNotification.remember(name: name, pairing: fingerprint)
    }

    /// Hide but retain name while key availability is unknown; forget only on checked pairing removal or change.
    static func name(pairing secret: Data?, defaults: UserDefaults? = SharedChatInbox.identityDefaults) -> String? {
        guard let defaults, let name = defaults.string(forKey: nameKey), let fingerprint = fingerprint(secret) else { return nil }
        guard defaults.string(forKey: pairingKey) == fingerprint else {
            forget(defaults: defaults)
            return nil
        }
        CommunicationNotification.remember(name: name, pairing: fingerprint)
        return name
    }

    static func forget(defaults: UserDefaults? = SharedChatInbox.identityDefaults) {
        defaults?.removeObject(forKey: nameKey)
        defaults?.removeObject(forKey: pairingKey)
        CommunicationNotification.forget()
    }
}
