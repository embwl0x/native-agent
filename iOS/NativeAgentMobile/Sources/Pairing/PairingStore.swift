import Foundation
import NativeAgentShared
import Observation
import Security
import CryptoKit
import UIKit
// Blueprint: | `PairingStore.swift` | Phone identity, Keychain transactions and the current Pair screen request; checked pairing evidence governs sense/delivery retention |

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


    private static let unconfirmed = Data([0])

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
            read: { SharedPairingKey.held() },
            update: { SharedPairingKey.update(Self.attributes($0, confirmation)) },
            add: { SharedPairingKey.add(Self.attributes($0, confirmation)) }
        )
    }

    private static func attributes(_ key: Data, _ confirmation: Data) -> [String: Any] {
        [
            kSecValueData as String: key,
            kSecAttrGeneric as String: confirmation,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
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
    @ObservationIgnored private var lastSecret: Data?
    private(set) var material: Material = .unavailable {
        didSet {
            if material != .unavailable, iCloudSyncEngine.shared.pairingStore === self {
                ChatStore.shared.pairingDidChange()
                iCloudSyncEngine.shared.invalidateSnapshots(pairing: iCloudPairingSecret)
            }
            if material != .unavailable, material.secret != lastSecret {
                lastSecret = material.secret
                if material.secret != nil, iCloudBridge.shared.pairingStore === self {
                    iCloudBridge.shared.clearMacConfirmationForConnectionRepair()
                }
            }
            if oldValue != material, request != .closed { openPairing() }
            if !repairPaused, oldValue != material, iCloudBridge.shared.pairingStore === self {
                PhonePlaces.shared.resume()
            }
        }
    }
    var iCloudPairingSecret: Data? { material.secret }

    func sensePairingIdentity() throws -> String? {
        guard !repairPaused else { throw SyncError.busy("I’m reconnecting to your Mac. Your choices are saved.") }
        switch material {
        case .unavailable:
            throw DeviceSyncError.underlying(
                message: """
                    The saved pairing key is unavailable. Retained phone senses and pending readings are unchanged; unlock the \(PhoneDevice.name) and \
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
    @ObservationIgnored private var acceptancesRead = 0
    private(set) var confirmationStep: String?
    private(set) var connectionRepairPending = UserDefaults.standard.bool(forKey: "mobile.pairing.connectionRepairPending")
    var isRepairingConnection = false
    var repairPaused: Bool { isRepairingConnection || connectionRepairPending }
    private(set) var secretStorageError: String?

    func clearPairingForConnectionRepair() throws {
        if !connectionRepairPending {
            ChatStore.shared.pauseForRepair(pairing: AgentNameCache.fingerprint(iCloudPairingSecret))
            UserDefaults.standard.set(true, forKey: "mobile.pairing.connectionRepairPending")
            connectionRepairPending = true
        }
        let status = SecItemDelete(SharedPairingKey.anywhere as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            pairingUnavailable("Couldn\u{2019}t remove the pairing from this \(PhoneDevice.name). Unlock it and try again.",
                               detail: "Pairing removal could not be verified (Keychain status \(status)). Retained sense state is unchanged.")
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        let verified = SharedPairingKey.held()
        guard verified.status == errSecItemNotFound else {
            pairingUnavailable("Couldn\u{2019}t remove the pairing from this \(PhoneDevice.name). Unlock it and try again.",
                               detail: "Pairing removal could not be verified (Keychain status \(verified.status)). Retained sense state is unchanged.")
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(verified.status == errSecSuccess ? errSecDecode : verified.status))
        }
        UserDefaults.standard.removeObject(forKey: Keys.iCloudPairingSecretLegacy)
        UserDefaults.standard.removeObject(forKey: Keys.lastMacConfirmation)
        confirmedFingerprint = nil
        confirmationStep = nil
        secretStorageError = nil
        material = .unavailable
    }

    private func finishConnectionRepair() {
        guard connectionRepairPending else { return }
        connectionRepairPending = false
        UserDefaults.standard.removeObject(forKey: "mobile.pairing.connectionRepairPending")
        let sync = iCloudSyncEngine.shared
        if let pairing = AgentNameCache.fingerprint(iCloudPairingSecret) { ChatStore.shared.resumeAfterRepair(pairing) }
        sync.invalidateSnapshots(pairing: iCloudPairingSecret)
        PhonePlaces.shared.resume()
        let mailboxes = sync.connectionRepairMailboxes()
        Task { [secret = iCloudPairingSecret] in
            do {
                try await iCloudSyncEngine.reconcileActionsForConnectionRepair(
                    transactions: mailboxes.transactions, responses: mailboxes.responses, currentSecret: secret)
            } catch { sync.syncError = "I couldn’t check pending actions. " + error.localizedDescription }
            guard secret == iCloudPairingSecret, !repairPaused else { return }
            await sync.settleUnobservedActionResponses()
        }
    }

    var isPaired: Bool {
        !connectionRepairPending && isICloudPaired && isICloudSigned
    }

    var isICloudSigned: Bool {
        iCloudPairingSecret != nil
    }

    var usesICloudTransport: Bool {
        iCloudPairingSecret != nil || (material == .unavailable && UserDefaults.standard.bool(forKey: Keys.lastMacConfirmation))
    }

    init() {
        let keychainRead = SharedPairingKey.held()
        if keychainRead.status == errSecSuccess,
           let keychainData = keychainRead.key, keychainData.count == 32 {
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
                secretStorageError = "Couldn\u{2019}t save the pairing on this \(PhoneDevice.name). Unlock it and try again."
                NSLog("""
                    [PairingStore] Pairing could not be saved in this \(PhoneDevice.name)'s Keychain (status \(saveStatus)). The original key is retained. Unlock the \
                    \(PhoneDevice.name) and check Keychain access before trying Connect again.
                    """)
                NSLog("""
                    [PairingStore] Pairing unavailable: Keychain migration failed (status=\(saveStatus)); source bytes retained. Repair \(PhoneDevice.name) Keychain \
                    access before pairing can resume.
                    """)
            }
        } else {
            if keychainRead.status == errSecItemNotFound,
               UserDefaults.standard.object(forKey: Keys.iCloudPairingSecretLegacy) == nil {
                if !connectionRepairPending {
                    material = .removed
                    AgentNameCache.forget()
                }
            } else {
                secretStorageError = "Couldn\u{2019}t read the pairing saved on this \(PhoneDevice.name). Unlock it and try again."
                NSLog("""
                    [PairingStore] The saved pairing key could not be read or has an invalid shape (Keychain status \(keychainRead.status)). Its bytes \
                    are retained. Unlock the \(PhoneDevice.name) and repair Keychain access before reconnecting.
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
            let result = SharedPairingKey.held()
            if result.status == errSecSuccess, let data = result.key, data.count == 32 {
                self.secretStorageError = nil
                self.restorePairing(data, confirmation: result.confirmation)
            } else if result.status == errSecItemNotFound,
                      UserDefaults.standard.object(forKey: Keys.iCloudPairingSecretLegacy) == nil {
                self.material = self.connectionRepairPending ? .unavailable : .removed
                self.secretStorageError = nil
            } else {
                self.pairingUnavailable("Couldn\u{2019}t read the pairing saved on this \(PhoneDevice.name). Unlock it and try again.", detail: """
                    The saved pairing key could not be verified after unlock (Keychain status \(result.status)). Retained sense state is unchanged; check the \
                    Mac connection.
                    """)
            }
            PhonePlaces.shared.resume()
            await iCloudSyncEngine.shared.resumeStorage()
            _ = await self.refreshFromCloudKit()
        }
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
        let existing = SharedPairingKey.held()
        if existing.status == errSecSuccess, existing.key == data {
            secretStorageError = nil
            restorePairing(data, confirmation: existing.confirmation)
            return true
        }
        let writeStatus = saveSecretToKeychain(data, confirmation: Self.unconfirmed)
        guard writeStatus == errSecSuccess else {
            pairingUnavailable("Couldn\u{2019}t save the pairing on this \(PhoneDevice.name). Unlock it and try again.", detail: """
                \(source) pairing Keychain write could not be verified (status \(writeStatus)). Unlock the \(PhoneDevice.name) and check the Mac connection; retained \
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

    enum Request: Equatable {
        case closed, ready, checking, preparing, asking(String), pending(String), missing, failed(String)
    }

    private(set) var request = Request.closed
    @ObservationIgnored private var connectionTask: Task<Void, Never>?

    var comparison: (code: String, fact: NAPhoneConnection.Fact)? {
        switch request {
        case .asking(let code):
            let mac = PhoneHand.shared.macName ?? "your Mac"
            return (code, .init(.waiting, "I have the key for \(mac). I’m asking to pair.", owner: .network, lever: NAPairingConfirmation.noAnswer))
        case .pending(let code):
            let line = PhoneHand.shared.macName.map { "Your request is waiting on \($0)." } ?? "Your request is waiting."
            return (code, .init(.waiting, line, owner: .personOnMac, lever: NAPairingConfirmation.pending))
        default: return nil
        }
    }

    private(set) var checkedPairing = false

    func checkPairing() async {
        guard let secret = iCloudPairingSecret, request == .closed, !connectionRepairPending, !isRepairingConnection else { return }
        checkedPairing = false
        let accepted = acceptancesRead
        let action = InboxAction.make(action: NAPairingConfirmation.status, payload: [:])
        do {
            let sync = iCloudSyncEngine.shared
            let message = try await sync.sendAction(action, intentionalNewRequest: true, showUnconfirmedNotice: false)
            let reply = try await sync.awaitResponse(msgId: message, expectedAction: action.action, hurried: false)
            guard !Task.isCancelled, secret == iCloudPairingSecret, accepted == acceptancesRead, request == .closed,
                  !connectionRepairPending, !isRepairingConnection, reply["transactionId"] == action.transactionId,
                  reply["ok"] == "true" else { return }
            switch reply["paired"] {
            case "true":
                if !isICloudPaired, reply[NAPairingConfirmation.acceptanceField]?.trimmedNonEmpty != nil {
                    try applyICloudPairing(acceptance: reply[NAPairingConfirmation.acceptanceField], secret: secret, answersThisRequest: true)
                }
            case "false":
                if isICloudPaired {
                    UserDefaults.standard.set(true, forKey: "NativeAgentMobile.pairingSkipped")
                    forgetConfirmation(secret)
                }
            default: return
            }
            checkedPairing = true
        } catch {
            if !Task.isCancelled { NSLog("[PairingStore] Mac pairing status unavailable: %@", error.localizedDescription) }
        }
    }

    func openPairing() {
        stopWaiting()
        iCloudBridge.shared.setup()
        if connectionRepairPending || (isICloudSigned && !isICloudPaired) { connect() }
    }

    func stopWaiting(closing: Bool = false) {
        connectionTask?.cancel()
        connectionTask = nil
        request = closing ? .closed : .ready
    }

    var canAsk: Bool {
        let bridge = iCloudBridge.shared
        return isICloudSigned && bridge.usesCloudKitDeviceTransport && ![.account, .installation].contains(bridge.pairingKeyRead)
    }

    func connect() {
        guard connectionTask == nil, !isRepairingConnection else { return }
        let bridge = iCloudBridge.shared
        bridge.setup()
        guard let secret = iCloudPairingSecret, canAsk else {
            request = .checking
            let hadKey = iCloudPairingSecret != nil
            connectionTask = Task {
                guard !Task.isCancelled else { return }
                await refreshFromCloudKit()
                guard !Task.isCancelled else { return }
                stopWaiting()
                if hadKey, canAsk { connect() }
            }
            return
        }
        request = .preparing
        connectionTask = Task { await askToPair(secret) }
    }

    private func askToPair(_ secret: Data) async {
        defer { if !Task.isCancelled { connectionTask = nil } }
        do {
            try Task.checkCancellation()
            let key = try await PhoneSigningIdentity.shared.key()
            try Task.checkCancellation()
            let code = NAPairingConfirmation.code(for: DeviceApprovalSignature.deviceID(publicKey: key.publicKey.rawRepresentation))
            request = .asking(code)
            await iCloudBridge.shared.pollIncomingNow()
            try Task.checkCancellation()
            let sync = iCloudSyncEngine.shared
            sync.pairingStore = self
            let action = InboxAction.make(action: "pairDevice", payload: [:])
            let result = try await sync.sendActionAndWait(action, intentionalNewRequest: true)
            try Task.checkCancellation()
            guard result["transactionId"] == action.transactionId else {
                throw SyncError.persistence("The Mac answered a different pairing request.")
            }
            if result["status"] == "pending" {
                request = .pending(code)
                return
            }
            let response = try sync.requireSuccessfulActionResponse(result)
            guard response["ok"] == "true" else { throw SyncError.macRejected("I couldn’t confirm this pairing. Tap Connect to try again.") }
            try applyICloudPairing(acceptance: response[NAPairingConfirmation.acceptanceField], secret: secret, answersThisRequest: true)
        } catch {
            guard !Task.isCancelled else { return }
            switch error {
            case ZoneFailure.missing: request = .missing
            case SyncError.macRejected(let reason): request = .failed(reason)
            default:
                await refreshFromCloudKit()
                guard !Task.isCancelled else { return }
                request = !canAsk ? .ready : .failed(PhoneNoticeCauses.shared.noted(IOSPairingPresentation.unfinishedPairing, cause: error.localizedDescription))
            }
        }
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
        try applyICloudPairing(acceptance: message.metadata?[NAPairingConfirmation.acceptanceField], secret: secret, answersThisRequest: false)
        return .confirmed
    }

    func applyICloudPairing(acceptance: String?, secret: Data, answersThisRequest: Bool) throws {
        guard secret == iCloudPairingSecret else { throw CancellationError() }
        if answersThisRequest { try pairingLanded(secret) }
        acceptancesRead &+= 1
        let accepted = acceptancesRead
        confirmationStep = "Finishing pairing with your Mac\u{2026}"
        Task {
            guard secret == iCloudPairingSecret, accepted == acceptancesRead else { return }
            let refusal: String?
            do { refusal = try await pairingAcknowledgementRefusal(acceptance: acceptance) }
            catch is CancellationError { return }
            catch {
                guard secret == iCloudPairingSecret, accepted == acceptancesRead else { return }
                confirmationStep = """
                    This \(PhoneDevice.name)\u{2019}s confirmation did not reach your Mac: \(error.localizedDescription) Your Mac sends its acceptance again \
                    when it next hears from this \(PhoneDevice.name).
                    """
                NSLog("[PairingStore] pairing acknowledgement not sent; the Mac asks again: %@", error.localizedDescription)
                if !answersThisRequest, case .pending = request { connect() }
                return
            }
            guard secret == iCloudPairingSecret, accepted == acceptancesRead else { return }
            if let reason = refusal {
                NSLog("[PairingStore] pairing acknowledgement refused by the Mac: %@", reason)
                if answersThisRequest {
                    forgetConfirmation(secret)
                }
                confirmationStep = isICloudPaired ? nil : "Your Mac did not take this \(PhoneDevice.name)\u{2019}s confirmation: \(reason)"
                return
            }
            confirmationStep = nil
            guard !answersThisRequest else { return }
            do { try pairingLanded(secret) }
            catch {
                NSLog("[PairingStore] the confirmed pairing could not be saved: %@", error.localizedDescription)
                guard comparison != nil else { return }
                stopWaiting()
                request = .failed(PhoneNoticeCauses.shared.noted("I couldn’t save your Mac’s confirmation. Unlock this \(PhoneDevice.name) and try again.",
                                                               cause: error.localizedDescription))
            }
        }
    }

    private func forgetConfirmation(_ secret: Data) {
        let status = saveSecretToKeychain(secret, confirmation: Self.unconfirmed)
        if status != errSecSuccess { NSLog("[PairingStore] the refused confirmation stays in the Keychain (status %d)", status) }
        UserDefaults.standard.removeObject(forKey: Keys.lastMacConfirmation)
        confirmedFingerprint = nil
        confirmationStep = nil
    }

    private func pairingLanded(_ secret: Data) throws {
        let existing = SharedPairingKey.held()
        guard existing.status == errSecSuccess, existing.key == secret else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(existing.status == errSecSuccess ? errSecDecode : existing.status))
        }
        let fingerprint = Data(SHA256.hash(data: secret))
        if existing.confirmation != fingerprint {
            let status = saveSecretToKeychain(secret, confirmation: fingerprint)
            guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        }
        UserDefaults.standard.set(true, forKey: Keys.lastMacConfirmation)
        confirmedFingerprint = fingerprint
        checkedPairing = true
        finishConnectionRepair()
        if request != .closed { stopWaiting() }
        macAcceptances &+= 1
    }

    private func pairingAcknowledgementRefusal(acceptance: String?) async throws -> String? {
        let answer = try await iCloudSyncEngine.shared.sendActionAndWait(.make(action: NAPairingConfirmation.acknowledgement,
            payload: [NAPairingConfirmation.acceptanceField: acceptance ?? ""]), intentionalNewRequest: true)
        if answer["ok"] == "true" { return nil }
        return answer["message"] ?? answer["error"] ?? "it gave no reason"
    }
}
