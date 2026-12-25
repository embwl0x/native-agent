import Foundation
import NativeAgentShared
// Blueprint: | `AgentNameCache.swift` | The agent's display name as this phone keeps it for its pairing: written by `remember`, read once when a pairing is taken up (`recalled`), and held after that by the sync engine |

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

    static func recalled(pairing secret: Data?, defaults: UserDefaults? = SharedChatInbox.identityDefaults) -> String? {
        guard let fingerprint = fingerprint(secret) else {
            forget(defaults: defaults)
            return nil
        }
        guard let name = defaults?.string(forKey: nameKey) else { return nil }
        guard defaults?.string(forKey: pairingKey) == fingerprint else {
            forget(defaults: defaults)
            return nil
        }
        remember(name, pairing: secret, defaults: defaults)
        return name
    }

    static func forget(defaults: UserDefaults? = SharedChatInbox.identityDefaults) {
        defaults?.removeObject(forKey: nameKey)
        defaults?.removeObject(forKey: pairingKey)
        CommunicationNotification.forget()
    }
}
