import CryptoKit
import Foundation
import Security
// Blueprint: | `SharedPairingKey.swift` | Where the pairing key lives in the Keychain: one item in the app group, read and written nowhere else, so the share extension signs with the key the app paired with; the item an earlier version kept to the app alone is moved in whole, its confirmation with it, and a failure stays a failure |

enum SharedPairingKey {
    private static let service = "com.nativeagent.mobile"
    private static let account = "iCloudPairingSecret"

    private static var group: String? {
        (Bundle.main.object(forInfoDictionaryKey: "NativeAgentAppGroupID") as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    static var anywhere: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private static func item(in group: String) -> [String: Any] {
        anywhere.merging([kSecAttrAccessGroup as String: group]) { _, shared in shared }
    }

    static func look() -> (status: OSStatus, key: Data?, confirmation: Data?) {
        guard let group else { return (errSecMissingEntitlement, nil, nil) }
        var query = item(in: group)
        query[kSecReturnData as String] = true
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        let held = found as? [String: Any]
        return (status, held?[kSecValueData as String] as? Data, held?[kSecAttrGeneric as String] as? Data)
    }

    static func read() -> Data? {
        let here = look()
        guard here.status == errSecSuccess, let key = here.key, key.count == 32,
              here.confirmation == nil || here.confirmation == Data(SHA256.hash(data: key)) else { return nil }
        return key
    }

    static func held() -> (status: OSStatus, key: Data?, confirmation: Data?) {
        let here = look()
        guard here.status == errSecItemNotFound, let group else { return here }
        let brought = SecItemUpdate(anywhere as CFDictionary, [kSecAttrAccessGroup as String: group] as CFDictionary)
        let moved = look()
        return moved.status == errSecItemNotFound ? (brought, nil, nil) : moved
    }

    static func update(_ attributes: [String: Any]) -> OSStatus {
        guard let group else { return errSecMissingEntitlement }
        return SecItemUpdate(item(in: group) as CFDictionary, attributes as CFDictionary)
    }

    static func add(_ attributes: [String: Any]) -> OSStatus {
        guard let group else { return errSecMissingEntitlement }
        return SecItemAdd(item(in: group).merging(attributes) { _, new in new } as CFDictionary, nil)
    }
}
