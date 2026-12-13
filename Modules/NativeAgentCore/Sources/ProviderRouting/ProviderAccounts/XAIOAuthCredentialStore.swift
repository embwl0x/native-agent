import Foundation
import PersistenceCore
import NativeAgentShared
// Blueprint: | `XAIOAuthCredentialStore.swift` | Locked xAI token storage, immutable Keychain references, refresh reads and sign-out cleanup |

enum XAIOAuthCredentialStore {
    static let referenceField = "oauth_tokens_keychain_ref"
    private static let service = "NativeAgent.xai-oauth"
    private static let secretFields = ["access_token", "refresh_token", "id_token"]

    private struct SignOut: Codable {
        let metadataHash: String
        let reference: String?
    }

    static func read(at path: URL) throws -> [String: Any] {
        try CredentialFileLock.withLock(path) {
            guard let data = try metadata(at: path) else { return [:] }
            return try resolve(ProviderStateValidation.credential(data: data))
        }
    }

    static func metadata(at path: URL) throws -> Data? {
        try CredentialFileLock.withLock(path) {
            guard try ProviderStateValidation.dataIfPresent(at: signOutPath(for: path)) == nil else {
                throw ProviderRoutingError.configurationFailed("xAI sign-out is pending cleanup.")
            }
            return try ProviderStateValidation.dataIfPresent(at: path)
        }
    }

    static func resumeSignOut(at path: URL) throws {
        guard try ProviderStateValidation.dataIfPresent(at: signOutPath(for: path)) != nil else { return }
        _ = try CredentialFileLock.withLock(path) { try finishSignOutLocked(at: path) }
    }

    static func resolve(_ object: [String: Any]) throws -> [String: Any] {
        guard object["tokens"] == nil, !secretFields.contains(where: { object[$0] != nil }) else {
            throw ProviderRoutingError.configurationFailed(
                "Saved xAI credentials contain plaintext tokens. Save the account through Providers to repair its Keychain storage.")
        }
        guard let reference = object[referenceField] as? String else { return object }
        guard UUID(uuidString: reference) != nil,
              let data = try DeviceSecretKeychain.read(service: service, account: reference) else {
            throw DeviceSecretKeychain.Failure.unavailable
        }
        let secrets = try ProviderStateValidation.credential(data: data)
        guard secrets["tokens"] == nil else {
            throw ProviderRoutingError.configurationFailed("Saved xAI credentials require a flat token set. Reconnect the account in Providers.")
        }
        var resolved = object
        for key in secretFields { resolved[key] = secrets[key] }
        return resolved
    }

    @discardableResult
    static func write(_ object: [String: Any], to path: URL) throws -> [String: Any] {
        try CredentialFileLock.withLock(path) {
            guard object["tokens"] == nil else {
                throw ProviderRoutingError.configurationFailed("xAI credentials require a flat token set; no credential was saved.")
            }
            try ProviderStateValidation.credential(object)
            let previous = try finishSignOutLocked(at: path) ? nil : ProviderStateValidation.dataIfPresent(at: path)
            let oldMetadata = try previous.map { try ProviderStateValidation.credential(data: $0) }
            let oldReference = oldMetadata?[referenceField] as? String
            let secrets = object.filter { secretFields.contains($0.key) }
            guard !secrets.isEmpty else { throw DeviceSecretKeychain.Failure.unavailable }
            let reference = UUID().uuidString
            let secretData = try JSONSerialization.data(withJSONObject: secrets, options: [.sortedKeys])
            try DeviceSecretKeychain.insert(secretData, service: service, account: reference)
            var metadata = object
            for key in secretFields { metadata.removeValue(forKey: key) }
            metadata[referenceField] = reference
            do {
                let data = try JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys])
                try DurableFiles.writeDataAtomicDurable(data, to: path.resolvingSymlinksInPath())
                guard try Data(contentsOf: path) == data else { throw DeviceSecretKeychain.Failure.unavailable }
                guard try DeviceSecretKeychain.read(service: service, account: reference) == secretData else {
                    throw DeviceSecretKeychain.Failure.unavailable
                }
            } catch {
                let persistenceFailure = error.localizedDescription
                let state: String
                do {
                    if let current = try ProviderStateValidation.dataIfPresent(at: path) {
                        let saved = try ProviderStateValidation.credential(data: current)
                        if saved[referenceField] as? String == reference {
                            state = "The new credential reference is on disk."
                        } else if current == previous {
                            state = "The preceding credential metadata is still on disk; its refresh grant may have been consumed."
                        } else {
                            state = "Different credential metadata is on disk."
                        }
                    } else { state = "The credential metadata is absent." }
                } catch {
                    throw ProviderRoutingError.configurationFailed("""
                        xAI credential save failed: \(persistenceFailure). Committed reference could not be read: \(error.localizedDescription). Keychain \
                        items were retained; repair the saved account in Providers.
                        """)
                }
                throw ProviderRoutingError.configurationFailed(
                    "xAI credential save failed: \(persistenceFailure). \(state) Keychain items were retained; repair the saved account in Providers.")
            }
            if let oldReference, oldReference != reference {
                do { try DeviceSecretKeychain.delete(service: service, account: oldReference) }
                catch { nativeLog("[xAI] Credentials saved; previous Keychain item cleanup failed: %@", error.localizedDescription) }
            }
            return metadata
        }
    }

    static func remove(at path: URL) throws {
        try CredentialFileLock.withLock(path) {
            if try finishSignOutLocked(at: path) { return }
            guard let data = try ProviderStateValidation.dataIfPresent(at: path) else { return }
            let object = try ProviderStateValidation.credential(data: data)
            let signOut = SignOut(metadataHash: SHA256Hex.of(data), reference: object[referenceField] as? String)
            try DurableFiles.writeDataAtomicDurable(JSONEncoder().encode(signOut), to: signOutPath(for: path))
            guard try finishSignOutLocked(at: path) else {
                throw ProviderRoutingError.configurationFailed("The pending xAI sign-out could not be read after saving it.")
            }
        }
    }

    private static func signOutPath(for path: URL) -> URL {
        path.appendingPathExtension("sign-out")
    }

    private static func finishSignOutLocked(at path: URL) throws -> Bool {
        let pending = signOutPath(for: path)
        guard let bytes = try ProviderStateValidation.dataIfPresent(at: pending) else { return false }
        let signOut = try JSONDecoder().decode(SignOut.self, from: bytes)
        let current = try ProviderStateValidation.dataIfPresent(at: path)
        guard signOut.metadataHash.count == 64, signOut.metadataHash.allSatisfy({ "0123456789abcdef".contains($0) }),
              signOut.reference.map({ UUID(uuidString: $0) != nil }) != false else {
            throw ProviderRoutingError.configurationFailed("The pending xAI sign-out is invalid. Sign-out could not finish.")
        }
        if let current {
            let metadata = try ProviderStateValidation.credential(data: current)
            guard SHA256Hex.of(current) == signOut.metadataHash, metadata[referenceField] as? String == signOut.reference else {
                throw ProviderRoutingError.configurationFailed("The pending xAI sign-out does not match the saved credential.")
            }
        }
        let directory = path.deletingLastPathComponent()
        try DurableFiles.syncDirectory(directory)
        if let reference = signOut.reference { try DeviceSecretKeychain.delete(service: service, account: reference) }
        if current != nil {
            try FileManager.default.removeItem(at: path)
            try DurableFiles.syncDirectory(directory)
        }
        try FileManager.default.removeItem(at: pending)
        try DurableFiles.syncDirectory(directory)
        return true
    }
}
