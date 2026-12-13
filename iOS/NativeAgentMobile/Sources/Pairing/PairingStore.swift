import Foundation
import NativeAgentShared
import Observation
import Security
import CryptoKit
import UIKit
// Blueprint: | `PairingStore.swift` | Sole phone identity/Keychain transaction owner; checked pairing evidence governs sense/delivery retention |

actor PhoneSigningIdentity {
    static let shared = PhoneSigningIdentity()
    private var cachedKey: Curve25519.Signing.PrivateKey?

    func key() throws -> Curve25519.Signing.PrivateKey {
        if let cachedKey { return cachedKey }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "NativeAgent.phoneSigning",
            kSecAttrAccount as String: "ed25519.v1",
            kSecAttrSynchronizable as String: false,
        ]
        var read = query
        read[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(read as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data {
            let key = try Curve25519.Signing.PrivateKey(rawRepresentation: data)
            cachedKey = key
            return key
        }
        guard status == errSecItemNotFound else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        let key = Curve25519.Signing.PrivateKey()
        var insert = query
        insert[kSecValueData as String] = key.rawRepresentation
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let saved = SecItemAdd(insert as CFDictionary, nil)
        guard saved == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(saved))
        }
        cachedKey = key
        return key
    }
    func signedActionData(
        _ action: InboxAction,
        secret: Data
    ) throws -> Data {
        let deviceKey = try self.key()
        guard action.clientId == DeviceApprovalSignature.deviceID(publicKey: deviceKey.publicKey.rawRepresentation) else {
            throw DeviceApprovalSignature.Failure.invalid
        }
        var signed = action
        signed.signature = nil
        signed.deviceSignature = nil
        signed.devicePublicKey = deviceKey.publicKey.rawRepresentation.base64EncodedString()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let deviceBody = try DeviceApprovalSignature.canonicalBody(encoder.encode(signed))
        signed.deviceSignature = try deviceKey.signature(for: deviceBody).base64EncodedString()
        let canonical = try BridgeMessage.innerActionCanonicalBody(encoder.encode(signed))
        signed.signature = BridgeMessage.hmacHex(of: canonical, secret: secret)
        return try encoder.encode(signed)
    }

}

@MainActor
@Observable
final class PairingStore {
    enum Material: Equatable {
        case unavailable
        case removed
        case installed(Data)

        var secret: Data? {
            if case .installed(let data) = self { return data }
            return nil
        }
    }
    private enum Keys {
        static let lastMacConfirmation = "mobile.pairing.macConfirmed"
        static let iCloudPairingSecretLegacy = "mobile.pairing.iCloudPairingSecret"
    }


    private static let keychainAccount = "iCloudPairingSecret"
    private static let keychainService = "com.nativeagent.mobile"

    private static let unconfirmed = Data([0])

    private func readSecretFromKeychain() -> (status: OSStatus, data: Data?, confirmation: Data?) {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
            kSecReturnData as String: true,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        let attributes = item as? [String: Any]
        return (status, attributes?[kSecValueData as String] as? Data, attributes?[kSecAttrGeneric as String] as? Data)
    }

    static func persistSecretTransaction(
        _ data: Data,
        confirmation: Data,
        read: () -> (OSStatus, Data?, Data?),
        update: (Data) -> OSStatus,
        add: (Data) -> OSStatus
    ) -> OSStatus {
        guard data.count == 32 else { return errSecParam }
        let existing = read()
        let writeStatus: OSStatus
        switch existing.0 {
        case errSecSuccess:
            writeStatus = update(data)
        case errSecItemNotFound:
            let addStatus = add(data)
            writeStatus = addStatus == errSecDuplicateItem ? update(data) : addStatus
        default:
            return existing.0
        }
        guard writeStatus == errSecSuccess else { return writeStatus }
        let verified = read()
        guard verified.0 == errSecSuccess, verified.1 == data, verified.2 == confirmation else { return errSecDecode }
        return errSecSuccess
    }

    @discardableResult
    private func saveSecretToKeychain(_ data: Data, confirmation: Data) -> OSStatus {
        Self.persistSecretTransaction(
            data,
            confirmation: confirmation,
            read: { self.readSecretFromKeychain() },
            update: { value in
                let query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: Self.keychainService,
                    kSecAttrAccount as String: Self.keychainAccount,
                ]
                let attributes: [String: Any] = [
                    kSecValueData as String: value,
                    kSecAttrGeneric as String: confirmation,
                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                ]
                return SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            },
            add: { value in
                let query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: Self.keychainService,
                    kSecAttrAccount as String: Self.keychainAccount,
                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                    kSecValueData as String: value,
                    kSecAttrGeneric as String: confirmation,
                ]
                return SecItemAdd(query as CFDictionary, nil)
            }
        )
    }

    private var confirmedFingerprint: Data?

    var isICloudPaired: Bool {
        guard let secret = iCloudPairingSecret else { return false }
        return confirmedFingerprint == Data(SHA256.hash(data: secret))
    }

    private func restorePairing(_ secret: Data, confirmation: Data?) {
        let fingerprint = Data(SHA256.hash(data: secret))
        let confirmed = confirmation.map { $0 == fingerprint } ?? UserDefaults.standard.bool(forKey: Keys.lastMacConfirmation)
        if confirmation != nil { UserDefaults.standard.set(confirmed, forKey: Keys.lastMacConfirmation) }
        confirmedFingerprint = confirmed ? fingerprint : nil
        material = .installed(secret)
    }
    private(set) var material: Material = .unavailable {
        didSet {
            if oldValue.secret != iCloudPairingSecret, iCloudSyncEngine.shared.pairingStore === self {
                iCloudSyncEngine.shared.invalidateSnapshots(pairing: iCloudPairingSecret)
            }
            if iCloudBridge.shared.pairingStore === self {
                switch material {
                case .unavailable: break
                case .removed:
                    iCloudBridge.shared.deliveryPairingDidChange()
                case .installed(let secret):
                    if !iCloudBridge.shared.deliveryPairingMatches(secret) {
                        iCloudBridge.shared.deliveryPairingDidChange()
                    }
                }
            }
            if oldValue != material, iCloudBridge.shared.pairingStore === self {
                PhonePlaces.shared.resume()
            }
        }
    }
    var iCloudPairingSecret: Data? { material.secret }

    func sensePairingIdentity() throws -> String? {
        switch material {
        case .unavailable:
            throw DeviceSyncError.underlying(
                message: """
                    The saved pairing key is unavailable. Retained phone senses and pending readings are unchanged; unlock the iPhone and \
                    check the Mac connection.
                    """)
        case .removed: return nil
        case .installed(let data):
            guard let identity = AgentNameCache.fingerprint(data) else {
                throw DeviceSyncError.notConfigured
            }
            return identity
        }
    }

    private func pairingUnavailable(_ person: String, detail: String) {
        secretStorageError = person
        material = .unavailable
        NSLog("[PairingStore] %@", detail)
    }
    private(set) var macAcceptances = 0
    private(set) var confirmationStep: String?
    private(set) var connectionRepairPending = UserDefaults.standard.bool(forKey: "mobile.pairing.connectionRepairPending")
    var isRepairingConnection = false
    private(set) var secretStorageError: String?

    func clearPairingForConnectionRepair() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            pairingUnavailable("Couldn\u{2019}t remove the pairing from this iPhone. Unlock it and try again.",
                               detail: "Pairing removal could not be verified (Keychain status \(status)). Retained sense state is unchanged.")
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        let verified = readSecretFromKeychain()
        guard verified.status == errSecItemNotFound else {
            pairingUnavailable("Couldn\u{2019}t remove the pairing from this iPhone. Unlock it and try again.",
                               detail: "Pairing removal could not be verified (Keychain status \(verified.status)). Retained sense state is unchanged.")
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(verified.status == errSecSuccess ? errSecDecode : verified.status))
        }
        connectionRepairPending = true
        UserDefaults.standard.set(true, forKey: "mobile.pairing.connectionRepairPending")
        UserDefaults.standard.removeObject(forKey: Keys.iCloudPairingSecretLegacy)
        UserDefaults.standard.removeObject(forKey: Self.knownSecretVersionKey)
        UserDefaults.standard.removeObject(forKey: Keys.lastMacConfirmation)
        confirmedFingerprint = nil
        confirmationStep = nil
        secretStorageError = nil
        material = .removed
    }

    func finishConnectionRepair() {
        connectionRepairPending = false
        UserDefaults.standard.removeObject(forKey: "mobile.pairing.connectionRepairPending")
    }

    var isPaired: Bool {
        isICloudPaired && isICloudSigned
    }

    var isICloudSigned: Bool {
        iCloudPairingSecret != nil
    }

    var usesICloudTransport: Bool {
        iCloudPairingSecret != nil || (material == .unavailable && UserDefaults.standard.bool(forKey: Keys.lastMacConfirmation))
    }

    private static let knownSecretVersionKey = "mobile.pairing.knownSecretVersion"

    var knownSecretVersion: Int64 {
        get { Int64(UserDefaults.standard.integer(forKey: Self.knownSecretVersionKey)) }
        set { UserDefaults.standard.set(Int(newValue), forKey: Self.knownSecretVersionKey) }
    }

    init() {
        let keychainRead = readSecretFromKeychain()
        if keychainRead.status == errSecSuccess,
           let keychainData = keychainRead.data, keychainData.count == 32 {
            restorePairing(keychainData, confirmation: keychainRead.confirmation)
        } else if keychainRead.status == errSecItemNotFound,
                  let b64 = UserDefaults.standard.string(forKey: Keys.iCloudPairingSecretLegacy),
                  let data = Data(base64Encoded: b64), data.count == 32 {
            let legacyConfirmed = UserDefaults.standard.bool(forKey: Keys.lastMacConfirmation)
            let confirmation = legacyConfirmed ? Data(SHA256.hash(data: data)) : Self.unconfirmed
            let saveStatus = saveSecretToKeychain(data, confirmation: confirmation)
            if saveStatus == errSecSuccess {
                UserDefaults.standard.removeObject(forKey: Keys.iCloudPairingSecretLegacy)
                restorePairing(data, confirmation: confirmation)
            } else {
                secretStorageError = "Couldn\u{2019}t save the pairing on this iPhone. Unlock it and try again."
                NSLog("""
                    [PairingStore] Pairing could not be saved in this iPhone's Keychain (status \(saveStatus)). The original key is retained. Unlock the \
                    iPhone and check Keychain access before trying Connect again.
                    """)
                NSLog("""
                    [PairingStore] Pairing unavailable: Keychain migration failed (status=\(saveStatus)); source bytes retained. Repair iPhone Keychain \
                    access before pairing can resume.
                    """)
            }
        } else {
            if keychainRead.status == errSecItemNotFound,
               UserDefaults.standard.object(forKey: Keys.iCloudPairingSecretLegacy) == nil {
                material = .removed
                AgentNameCache.forget()
            } else {
                secretStorageError = "Couldn\u{2019}t read the pairing saved on this iPhone. Unlock it and try again."
                NSLog("""
                    [PairingStore] The saved pairing key could not be read or has an invalid shape (Keychain status \(keychainRead.status)). Its bytes \
                    are retained. Unlock the iPhone and repair Keychain access before reconnecting.
                    """)
            }
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(protectedDataBecameAvailable),
            name: UIApplication.protectedDataDidBecomeAvailableNotification,
            object: nil
        )

        Task { @MainActor [weak self] in
            guard let self else { return }
            iCloudBridge.shared.pairingStore = self
            iCloudBridge.shared.setup()
        }
    }


    @objc private nonisolated func protectedDataBecameAvailable() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = self.readSecretFromKeychain()
            if result.status == errSecSuccess, let data = result.data, data.count == 32 {
                self.secretStorageError = nil
                self.restorePairing(data, confirmation: result.confirmation)
            } else if result.status == errSecItemNotFound,
                      UserDefaults.standard.object(forKey: Keys.iCloudPairingSecretLegacy) == nil {
                self.material = .removed
                self.secretStorageError = nil
            } else {
                self.pairingUnavailable("Couldn\u{2019}t read the pairing saved on this iPhone. Unlock it and try again.", detail: """
                    The saved pairing key could not be verified after unlock (Keychain status \(result.status)). Retained sense state is unchanged; check the \
                    Mac connection.
                    """)
            }
            _ = await self.refreshFromCloudKit()
        }
    }

    nonisolated static func synchronizeKVS() async throws {
        let synchronized = await Task.detached(priority: .utility) {
            NSUbiquitousKeyValueStore.default.synchronize()
        }.value
        guard synchronized else { throw SyncError.persistence("iCloud key-value synchronization was not accepted.") }
    }

    @discardableResult
    func applyCloudKitPairingSecret(_ data: Data) -> Bool {
        guard !isRepairingConnection, data.count == 32, iCloudPairingSecret != data else { return false }
        return installPairingSecret(data, source: "CloudKit")
    }

    private func installPairingSecret(_ data: Data, source: String) -> Bool {
        guard data.count == 32 else {
            NSLog("[PairingStore] \(source) pairing rejected: expected 32 bytes, received \(data.count)")
            return false
        }
        let existing = readSecretFromKeychain()
        if existing.status == errSecSuccess, existing.data == data {
            secretStorageError = nil
            restorePairing(data, confirmation: existing.confirmation)
            return true
        }
        let writeStatus = saveSecretToKeychain(data, confirmation: Self.unconfirmed)
        guard writeStatus == errSecSuccess else {
            pairingUnavailable("Couldn\u{2019}t save the pairing on this iPhone. Unlock it and try again.", detail: """
                \(source) pairing Keychain write could not be verified (status \(writeStatus)). Unlock the iPhone and check the Mac connection; retained \
                sense state is unchanged.
                """)
            return false
        }
        UserDefaults.standard.removeObject(forKey: Keys.lastMacConfirmation)
        confirmedFingerprint = nil
        confirmationStep = nil
        secretStorageError = nil
        material = .installed(data)
        NSLog("[PairingStore] \(source) pairing installed transactionally")
        return true
    }

    @discardableResult
    func refreshFromCloudKit() async -> (materialChanged: Bool, read: Result<Void, any Error>) {
        guard !isRepairingConnection else { return (false, .failure(SyncError.busy("Connection repair is in progress."))) }
        let previousSecret = iCloudPairingSecret
        let read = await iCloudBridge.shared.readMacPairingKey()
        return (iCloudPairingSecret != previousSecret, read.map { _ in () })
    }

    enum ConfirmationDisposition {
        case confirmed
        case notAddressedToThisPhone
    }

    func receiveConfirmation(_ message: BridgeMessage, secret: Data, isCurrent: () -> Bool) async throws -> ConfirmationDisposition {
        let key = try await PhoneSigningIdentity.shared.key()
        guard isCurrent(), !isRepairingConnection, secret == iCloudPairingSecret else { throw CancellationError() }
        let deviceID = DeviceApprovalSignature.deviceID(publicKey: key.publicKey.rawRepresentation)
        guard message.metadata?[NAPairingConfirmation.deviceField] == deviceID else { return .notAddressedToThisPhone }
        try applyICloudPairing(acceptance: message.metadata?[NAPairingConfirmation.acceptanceField], secret: secret)
        finishConnectionRepair()
        return .confirmed
    }

    func applyICloudPairing(acceptance: String?, secret: Data, alreadyAcknowledged: Bool = false) throws {
        guard secret == iCloudPairingSecret else { throw CancellationError() }
        let existing = readSecretFromKeychain()
        guard existing.status == errSecSuccess, existing.data == secret else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(existing.status == errSecSuccess ? errSecDecode : existing.status))
        }
        let fingerprint = Data(SHA256.hash(data: secret))
        if existing.confirmation != fingerprint {
            let status = saveSecretToKeychain(secret, confirmation: fingerprint)
            guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        }
        UserDefaults.standard.set(true, forKey: Keys.lastMacConfirmation)
        confirmedFingerprint = fingerprint
        macAcceptances &+= 1
        if alreadyAcknowledged {
            confirmationStep = nil
            return
        }
        confirmationStep = "Finishing pairing with your Mac\u{2026}"
        Task {
            guard secret == iCloudPairingSecret else { return }
            do {
                let refusal = try await pairingAcknowledgementRefusal(acceptance: acceptance)
                guard secret == iCloudPairingSecret else { return }
                if let reason = refusal {
                    confirmationStep = "Your Mac did not take this phone\u{2019}s confirmation: \(reason)"
                    NSLog("[PairingStore] pairing acknowledgement refused by the Mac: %@", reason)
                } else {
                    confirmationStep = nil
                }
            } catch is CancellationError {
            } catch {
                guard secret == iCloudPairingSecret else { return }
                confirmationStep = """
                    This phone\u{2019}s confirmation did not reach your Mac: \(error.localizedDescription) Your Mac sends its acceptance again \
                    when it next hears from this phone.
                    """
                NSLog("[PairingStore] pairing acknowledgement not sent; the Mac asks again: %@", error.localizedDescription)
            }
        }
    }

    func pairingAcknowledgementRefusal(acceptance: String?) async throws -> String? {
        let answer = try await iCloudSyncEngine.shared.sendActionAndWait(.make(action: NAPairingConfirmation.acknowledgement,
            payload: [NAPairingConfirmation.acceptanceField: acceptance ?? ""]), intentionalNewRequest: true)
        if answer["ok"] == "true" || answer["message"] == "Unknown action: \(NAPairingConfirmation.acknowledgement)" { return nil }
        return answer["message"] ?? answer["error"] ?? "it gave no reason"
    }
}
