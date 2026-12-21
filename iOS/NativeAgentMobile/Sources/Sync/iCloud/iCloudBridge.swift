import Foundation
import Observation
import OSLog
import NativeAgentShared
import UIKit
import CloudKit
// Blueprint: | `iCloudBridge.swift` | Authenticated receive admission, consumer dispatch and durable settlement |

typealias KVSKey = NativeAgentICloudBridgeConstants.KVSKey

@MainActor
@Observable
final class iCloudBridge {
    static let shared = iCloudBridge()

    var available: Bool = false
    private(set) var lastMacConfirmationAt: Date?

    func recordMacConfirmation(at timestamp: Date) {
        guard timestamp > (lastMacConfirmationAt ?? .distantPast) else { return }
        lastMacConfirmationAt = timestamp
    }

    struct MacPairingKeyReading: Equatable {
        let recordKey: Data?
        let phoneKey: Data
        let failure: String?
        var publishedAt: Date? = nil

        var rechecked = false

        func isCurrent(_ held: Data?) -> Bool { failure == nil && recordKey != nil && recordKey == phoneKey && phoneKey == held }
    }
    var macPairingKey: MacPairingKeyReading?
    var pushSubscriptionsReady: Bool?

    func clearMacConfirmationForConnectionRepair() {
        lastMacConfirmationAt = nil
    }
    var lastSyncAt: Date? {
        didSet {
            PhoneRequests.shared.syncDidSucceed()
            Task { await PhonePlaces.shared.publish() }
            PhoneSenses.shared.publish()
        }
    }
    var syncStatus: String = "iCloud not checked"
    var accountFailure: DeviceSyncAccountFailure?
    @ObservationIgnored private(set) var accountFailureGeneration: UInt64 = 0

    func recordAccountFailure(_ failure: DeviceSyncAccountFailure) {
        accountFailureGeneration &+= 1
        accountFailure = failure
        syncStatus = DeviceSyncAccountFailure.phoneMessage
    }

    let kvs = NSUbiquitousKeyValueStore.default
    var deviceTransport: CloudKitDeviceTransport?
    var usesCloudKitDeviceTransport: Bool { deviceTransport != nil }
    @ObservationIgnored var onTransportSucceeded: (() -> Void)?
    @ObservationIgnored var deviceDrainInFlight = false
    @ObservationIgnored var deviceDrainQueued = false
    @ObservationIgnored var foregroundReceiveTask: Task<Void, Never>?
    @ObservationIgnored var foregroundPresenceTask: Task<Void, Never>?
    @ObservationIgnored var foregroundReceiveID: UUID?
    @ObservationIgnored var foregroundPresenceID: UUID?
    @ObservationIgnored var foregroundCatchUpTask: Task<Void, Never>?
    @ObservationIgnored var unacceptedDeliveries: [String: String] = [:]
    @ObservationIgnored private var deliveryPairingKey: String?
    private static let missingPairingRefusal = "this phone has no pairing key"
    static let signatureRefusal = "its signature does not match this phone's pairing"
    static let pairingConfirmationRefusal = "its pairing confirmation could not be checked or saved"
    static let consumerRefusal = "nothing on this phone is listening for it yet"
    static let chatConsumerRefusal = "the chat is not listening yet"
    private static let refusedRecordsKept = 200

    func deliveryPairingMatches(_ secret: Data) -> Bool {
        deliveryPairingKey == "mobile.icloud.unaccepted.\(SHA256Hex.of(secret))"
    }

    func deliveryPairingDidChange() {
        guard let material = pairingStore?.material, material != .unavailable else { return }
        let key = material.secret.map { "mobile.icloud.unaccepted.\(SHA256Hex.of($0))" }
        guard deliveryPairingKey != key else { return }
        let stored: [String: String]
        if let key, let raw = userDefaults.object(forKey: key) {
            guard let records = raw as? [String: String] else {
                syncStatus = "Pending Mac deliveries could not be read. Repair this iPhone's saved connection state before sending again."
                return
            }
            stored = records
        } else { stored = [:] }
        deliveryPairingKey = key
        unacceptedDeliveries = stored
        if key != nil {
            Task { await self.reconsiderRefusedMacRecords(repairedReasons: [Self.missingPairingRefusal, Self.signatureRefusal]) }
        }
    }

    func persistUnacceptedDeliveries() {
        guard let deliveryPairingKey else { return }
        if userDefaults.dictionary(forKey: deliveryPairingKey) as? [String: String] != unacceptedDeliveries {
            userDefaults.set(unacceptedDeliveries, forKey: deliveryPairingKey)
        }
    }

    private func acceptDelivery(_ message: BridgeMessage) async -> Bool {
        guard let correlation = message.correlationID else { return true }
        let generation = setupGeneration
        let secret = pairingStore?.iCloudPairingSecret
        guard await PhonePlaces.shared.acceptDelivery(correlation), setupGeneration == generation,
              pairingStore?.iCloudPairingSecret == secret else { return false }
        guard await PhoneSenses.shared.acceptDelivery(correlation), setupGeneration == generation,
              pairingStore?.iCloudPairingSecret == secret else { return false }
        retireDelivery(for: correlation)
        return true
    }

    func retireDelivery(for correlation: String) {
        guard unacceptedDeliveries.values.contains(correlation) else { return }
        unacceptedDeliveries = unacceptedDeliveries.filter { $0.value != correlation }
        persistUnacceptedDeliveries()
    }

    func isAwaitingMacAcceptance(_ correlation: String) -> Bool {
        unacceptedDeliveries.values.contains(correlation)
    }
    private let userDefaults: UserDefaults
    private let unverifiedStorage: MobileLocalStorage
    private(set) var unverifiedRecords: [ICloudUnverifiedRecord] = []
    private(set) var unverifiedRecordsError: String?
    private let unverifiedRecordsKey = "mobile.icloud.unverifiedRecords.v1"

    func retainUnverified(_ msg: BridgeMessage, secret: Data, version: Int64, reason: String) async {
        let prior = unverifiedRecords
        unverifiedRecords.removeAll { $0.id == msg.id }
        unverifiedRecords.append(.init(id: msg.id, kind: msg.metadata?["kind"] ?? "chat",
            sender: msg.sender, timestamp: msg.timestamp, reason: reason,
            pairingVersion: version, keyDigest: SHA256Hex.of(secret)))
        if unverifiedRecords.count > Self.refusedRecordsKept { unverifiedRecords.removeFirst(unverifiedRecords.count - Self.refusedRecordsKept) }
        if unverifiedRecords != prior { await persistUnverifiedRecords() }
        NSLog("[iCloudBridge] verification_deferred id=%@ kind=%@ sender=%@ timestamp=%@ pairing_version=%lld reason=%@",
              msg.id, msg.metadata?["kind"] ?? "chat", msg.sender,
              ISO8601DateFormatter().string(from: msg.timestamp), version, reason)
    }

    func settleUnverifiedRecords(currentKey: Data) async {
        let current = "mobile.icloud.unaccepted.\(SHA256Hex.of(currentKey))"
        for key in userDefaults.dictionaryRepresentation().keys where key.hasPrefix("mobile.icloud.unaccepted.") && key != current {
            userDefaults.removeObject(forKey: key)
        }
        guard !unverifiedRecords.isEmpty else { return }
        NSLog("[iCloudBridge] let go of %d unverified records signed with other keys", unverifiedRecords.count)
        unverifiedRecords = []
        await persistUnverifiedRecords()
    }

    private func persistUnverifiedRecords() async {
        guard unverifiedRecordsError == nil else { return }
        let records = unverifiedRecords
        do {
            unverifiedStorage.save(key: unverifiedRecordsKey, value: { records }, onError: { _ in  })
            try await unverifiedStorage.flush()
        } catch {
            unverifiedRecordsError = """
                Verification history could not be saved: \(error.localizedDescription). Repair iPhone local storage; existing saved \
                bytes are retained.
                """
        }
    }
    @ObservationIgnored var messageHandlers: [UUID: (BridgeMessage) -> Void] = [:]
    @ObservationIgnored var rejectionHandlers: [UUID: (ICloudBridgeRejectedMessage) -> Void] = [:]
    @ObservationIgnored var resyncHintHandlers: [UUID: (BridgeMessage) -> Void] = [:]
    @ObservationIgnored private var seenMacRecords: [String: Date] = [:]
    @ObservationIgnored private var seenMacRecordsDirty = false
    private(set) var failingMacRecords: [String: FailingMacRecord] = [:]
    private nonisolated static let failingMacRecordsURL = URL.applicationSupportDirectory.appending(path: "failing-mac-records.json")
    @ObservationIgnored private var receiveLedgersLoaded = false
    @ObservationIgnored private var receiveLedgerRestoration: Task<Bool, Never>?
    private let receiveLedgerRead = LatestRead()
    @ObservationIgnored var deviceIncomingSetupTask: Task<Void, Never>?
    @ObservationIgnored private(set) var setupGeneration = 0
    private nonisolated static let seenMacRecordsURL = URL.applicationSupportDirectory.appending(path: "seen-mac-records.json")

    @ObservationIgnored weak var pairingStore: PairingStore?

    init(
        deviceTransport: CloudKitDeviceTransport? = nil,
        pairingStore: PairingStore? = nil,
        userDefaults: UserDefaults = .standard
    ) {
        self.userDefaults = userDefaults
        self.unverifiedStorage = MobileLocalStorage(defaults: userDefaults)
        self.deviceTransport = deviceTransport
        self.pairingStore = pairingStore
        Task { await restoreReceiveLedgers() }
    }

    func restoreReceiveLedgers() async -> Bool {
        if receiveLedgersLoaded { return true }
        if let receiveLedgerRestoration { return await receiveLedgerRestoration.value }
        let task = Task {
            do {
                unverifiedRecords = try await unverifiedStorage.read([ICloudUnverifiedRecord].self, key: unverifiedRecordsKey) ?? []
            } catch { unverifiedRecordsError = "Verification history could not be read: \(error.localizedDescription). Its saved bytes will not be replaced." }
            let result = await receiveLedgerRead.read({
                await VolumeIO.result {
                    (try Self.readReceiveLedger([String: Date].self, at: Self.seenMacRecordsURL),
                     try Self.readReceiveLedger([String: FailingMacRecord].self, at: Self.failingMacRecordsURL))
                }
            }, publish: { result in
                switch result {
                case .success(let (seen, failing)):
                    seenMacRecords = seen
                    failingMacRecords = failing
                    receiveLedgersLoaded = true
                case .failure(let error):
                    syncStatus = "Mac receive history could not be read: \(error.localizedDescription). "
                        + "Repair iPhone local storage; saved records remain untouched."
                }
            })
            if case .success = result { return true }
            return false
        }
        receiveLedgerRestoration = task
        let restored = await task.value
        receiveLedgerRestoration = nil
        return restored
    }

    private nonisolated static func readReceiveLedger<Value: Decodable & Sendable>(_ type: [String: Value].Type, at url: URL) throws -> [String: Value] {
        let data: Data
        do { data = try VolumeIO.contents(of: url) }
        catch CocoaError.fileReadNoSuchFile { return [:] }
        return try JSONDecoder().decode(type, from: data)
    }

    private func recordSeenMacRecord(_ id: String) async -> Bool {
        guard seenMacRecords[id] == nil else { return await persistSeenMacRecords() }
        let receivedAt = Date()
        seenMacRecords[id] = receivedAt
        guard await persistSeenMacRecords() else {
            if seenMacRecords[id] == receivedAt {
                seenMacRecords.removeValue(forKey: id)
                seenMacRecordsDirty = true
            }
            return false
        }
        return true
    }

    @ObservationIgnored var isSetUp = false

    func setup() {
        guard !isSetUp else { return }
        isSetUp = true
        setupGeneration += 1
        syncStatus = "iCloud connecting…"
        NotificationCenter.default.removeObserver(self, name: .CKAccountChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(cloudKitAccountDidChange(_:)), name: .CKAccountChanged, object: nil)

        do { try configureDeviceTransportIfAvailable() }
        catch {
            isSetUp = false
            available = false
            syncStatus = "CloudKit unavailable: \(error.localizedDescription)"
            return
        }

        if deviceTransport != nil {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(kvsDidChange(_:)),
                name: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                object: kvs
            )
            Task {
                do { try await PairingStore.synchronizeKVS() }
                catch { syncStatus = error.localizedDescription }
            }
            available = true
            syncStatus = "CloudKit ready"
            return
        }

        available = false
        syncStatus = "CloudKit unavailable: no transport was constructed. Install the current signed iPhone app with its iCloud entitlement."
    }

    var pairingSecretForPhoneRequests: Data? { pairingStore?.iCloudPairingSecret }

    @discardableResult
    func pollIncomingNow(recovery: DeviceSyncRecovery = .init()) async -> Bool {
        guard recovery.isActive else { return false }
        if deviceTransport != nil {
            return await drainDeviceTransport(recovery: recovery)
        }
        syncStatus = "CloudKit unavailable. Check pairing and install the current signed iPhone app."
        return false
    }

    @MainActor
    func handleIncomingFromTransport(_ msg: BridgeMessage) async -> Bool {
        let generation = setupGeneration
        guard await restoreReceiveLedgers(), generation == setupGeneration else { return false }
        let (admitted, refusal) = await admitIncoming(msg)
        if admitted {
            if failingMacRecords.removeValue(forKey: msg.id) != nil { return await saveReceiveLedgers() }
            return true
        }
        guard generation == setupGeneration else { return false }
        await retainRefusedMacRecord(msg, reason: refusal ?? "this phone did not take it")
        return false
    }

    @MainActor
    private func admitIncoming(_ msg: BridgeMessage) async -> (Bool, String?) {
        var refusal: String?
        let admitted = await admitIncoming(msg) { reason in
            refusal = reason
            return false
        }
        return (admitted, refusal)
    }

    private func admitIncoming(_ msg: BridgeMessage, refuse: (String) -> Bool) async -> Bool {
        let generation = setupGeneration
        guard pairingStore?.isRepairingConnection != true else { return refuse("a pairing repair is in progress") }
        let mobileSourceKey: String
        do { mobileSourceKey = try NativeAgentICloudBridgeConstants.mobileSourceKey }
        catch { syncStatus = error.localizedDescription; return refuse("this phone's source key is unavailable") }
        let kind = msg.metadata?["kind"]
        if seenMacRecords[msg.id] != nil { return await saveSeenMacRecords() }
        if let tsk = msg.metadata?["targetSourceKey"], !tsk.isEmpty,
           tsk != ChatRuntimeControls.deviceSourceKey,
           tsk.trimmingCharacters(in: .whitespacesAndNewlines) != mobileSourceKey {
            guard await recordSeenMacRecord(msg.id) else { return refuse("its handled-record memory could not be saved") }
            return true
        }

        if msg.metadata?["kind"] == "signature_invalid_resync" {
            if let field = msg.unsignedResyncHintFailure {
                NSLog("[iCloudBridge] malformed resync hint consumed id=%@ field=%@", msg.id, field)
                syncStatus = "Ignored a malformed iCloud pairing refresh hint"
                guard await recordSeenMacRecord(msg.id) else { return refuse("its handled-record memory could not be saved") }
                guard generation == setupGeneration else { return false }
                return true
            }
            guard await recordSeenMacRecord(msg.id) else { return refuse("its handled-record memory could not be saved") }
            guard generation == setupGeneration else { return false }
            syncStatus = "iCloud pairing refresh from Mac"
            if let pairingStore, (await pairingStore.refreshFromCloudKit()).materialChanged {
                NSLog("[iCloudBridge] signature_invalid_resync applied — new HMAC installed")
                for handler in resyncHintHandlers.values { handler(msg) }
            }
            return true
        }

        guard kind == "notification" || kind == "icloud_action_response" || kind == PhoneRequest.messageKind
                || kind == NAPairingConfirmation.messageKind || !messageHandlers.isEmpty
                || !rejectionHandlers.isEmpty else { return refuse(Self.consumerRefusal) }
        guard let secret = pairingStore?.iCloudPairingSecret else { return refuse(Self.missingPairingRefusal) }

        let verified = await Self.verifyReply(msg, secret: secret)
        guard generation == setupGeneration, pairingStore?.iCloudPairingSecret == secret,
              pairingStore?.isRepairingConnection != true else { return false }
        if !verified {
            let reading = macPairingKey
            let newerThanKey = reading?.publishedAt.map { msg.timestamp >= $0 } ?? true
            if reading?.isCurrent(secret) != true || (newerThanKey && reading?.rechecked != true) {
                let refresh = await readMacPairingKey(rechecked: reading?.isCurrent(secret) == true)
                guard generation == setupGeneration else { return false }
                if case .success(true) = refresh { return await admitIncoming(msg, refuse: refuse) }
            }
            if macPairingKey?.isCurrent(pairingStore?.iCloudPairingSecret) == true {
                NSLog("[iCloudBridge] dropped Mac record %@ signed with another key (written %@)", msg.id,
                      NativeTimestampFormat.fractionalZulu(msg.timestamp))
                seenMacRecords[msg.id] = seenMacRecords[msg.id] ?? Date()
                seenMacRecordsDirty = true
                return generation == setupGeneration
            }
            if !rejectionHandlers.isEmpty {
                await retainUnverified(msg, secret: secret,
                    version: pairingStore?.knownSecretVersion ?? 0,
                    reason: msg.sender != "mac" ? "sender_invalid" : msg.signature == nil ? "signature_missing" : "signature_mismatch")
            }
            NSLog("[iCloudBridge] signature_invalid id=%@ kind=%@ sender=%@ signed=%d session=%@",
                  msg.id, msg.metadata?["kind"] ?? "-", msg.sender, msg.signature == nil ? 0 : 1, msg.sessionID ?? "-")
            let rejection = ICloudBridgeRejectedMessage(
                messageID: msg.id, correlationID: nil, reason: "signature_invalid")
            syncStatus = rejection.userMessage
            for handler in rejectionHandlers.values { handler(rejection) }
            return refuse(Self.signatureRefusal)
        }
        if unverifiedRecords.contains(where: { $0.id == msg.id }) {
            unverifiedRecords.removeAll { $0.id == msg.id }
            await persistUnverifiedRecords()
        }
        guard generation == setupGeneration, pairingStore?.isRepairingConnection != true else { return false }

        guard await acceptDelivery(msg) else { return refuse("its delivery receipt was not accepted") }
        guard generation == setupGeneration else { return false }

        recordMacConfirmation(at: msg.timestamp)
        guard await dispatchIncoming(msg, secret: secret, generation: generation, refuse: refuse) else { return false }
        guard await recordSeenMacRecord(msg.id) else { return refuse("its handled-record memory could not be saved") }
        return generation == setupGeneration
    }

    private func dispatchIncoming(_ msg: BridgeMessage, secret: Data, generation: Int, refuse: (String) -> Bool) async -> Bool {
        let kind = msg.metadata?["kind"]
        let status: String?
        if kind == PhoneRequest.messageKind {
            guard let requestSecret = pairingStore?.iCloudPairingSecret,
                  msg.verifySignature(secret: requestSecret),
                  await PhoneRequests.shared.accept(msg, secret: requestSecret) else { return refuse("the phone request was not accepted") }
            status = nil
        } else if kind == "icloud_action_response" {
            guard let actionID = msg.correlationID,
                  await iCloudSyncEngine.shared.persistCloudKitActionResponse(
                    msg.text,
                    actionID: actionID
                  ) else {
                return refuse("its action response could not be saved")
            }
            status = "Received action response from Mac"
        } else if kind == "notification" {
            guard await NativeAgentBridgeNotificationScheduler.schedule(msg) else { return refuse("its notification receipt was not handed to the Mac") }
            status = "Received notification from Mac"
        } else if kind == NAPairingConfirmation.messageKind {
            guard let pairingStore else { return refuse(Self.missingPairingRefusal) }
            do {
                _ = try await pairingStore.receiveConfirmation(msg, secret: secret) {
                    generation == setupGeneration && self.pairingStore === pairingStore
                }
            } catch {
                guard generation == setupGeneration else { return false }
                syncStatus = "Pairing confirmation is pending: \(error.localizedDescription)"
                return refuse(Self.pairingConfirmationRefusal)
            }
            status = nil
        } else {
            guard !messageHandlers.isEmpty else { return refuse(Self.chatConsumerRefusal) }
            status = "Received from Mac"
        }
        guard generation == setupGeneration else { return false }
        if kind != PhoneRequest.messageKind, kind != "icloud_action_response", kind != "notification", kind != NAPairingConfirmation.messageKind {
            if kind == "text_delta" || [nil, "reply", "final", "error", "cancelled"].contains(kind) {
                NSLog("[phone-pipe] received kind=%@ correlation=%@ seq=%@ writtenAt=%@ receivedAt=%@",
                    kind ?? "reply", msg.correlationID ?? "-", msg.metadata?["seq"] ?? "-",
                    NativeTimestampFormat.fractionalZulu(msg.timestamp), NativeTimestampFormat.fractionalZulu(Date()))
            }
            for handler in Array(messageHandlers.values) { handler(msg) }
        }
        if let status { lastSyncAt = Date(); syncStatus = status }
        return true
    }

    static func verifyReply(
        _ message: BridgeMessage,
        secret: Data
    ) async -> Bool {
        guard message.sender == "mac" else { return false }
        return await Task.detached(priority: .userInitiated, operation: { message.verifySignature(secret: secret) }).value
    }

    @objc nonisolated func kvsDidChange(_ note: Notification) {
        let changedKeys = note.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String]
        guard changedKeys == nil || changedKeys?.contains(KVSKey.newMessageInDrive) == true else { return }
        Task { @MainActor in await self.drainDeviceTransport() }
    }

    func tearDown() {
        setupGeneration += 1
        stopForegroundReceiving()
        deviceIncomingSetupTask?.cancel()
        deviceIncomingSetupTask = nil
        NotificationCenter.default.removeObserver(self)
        deviceTransport = nil
        deliveryPairingKey = nil
        unacceptedDeliveries = [:]
        deviceDrainInFlight = false
        deviceDrainQueued = false
        Task { _ = await saveSeenMacRecords() }
        available = false
        lastSyncAt = nil
        accountFailureGeneration &+= 1
        accountFailure = nil
        syncStatus = "iCloud disconnected"
        isSetUp = false
        iCloudSyncEngine.shared.tearDown()
    }

    private func retainRefusedMacRecord(_ message: BridgeMessage, reason: String) async {
        let firstRefusedAt = failingMacRecords[message.id]?.firstRefusedAt ?? Date()
        failingMacRecords[message.id] = FailingMacRecord(message: message, reason: reason, firstRefusedAt: firstRefusedAt)
        if failingMacRecords.count > Self.refusedRecordsKept {
            for (id, _) in failingMacRecords.sorted(by: { $0.value.firstRefusedAt < $1.value.firstRefusedAt })
                .prefix(failingMacRecords.count - Self.refusedRecordsKept) { failingMacRecords.removeValue(forKey: id) }
        }
        _ = await saveReceiveLedgers()
    }

    @discardableResult
    func reconsiderRefusedMacRecords(repairedReasons: Set<String>, recovery: DeviceSyncRecovery = .init()) async -> Int {
        guard recovery.isActive, await restoreReceiveLedgers() else { return 0 }
        let generation = setupGeneration
        let repaired = failingMacRecords.filter { repairedReasons.contains($0.value.reason) }.map(\.key)
        var accepted = 0
        for id in repaired {
            guard generation == setupGeneration, recovery.isActive else { break }
            if await reconsiderRefusedMacRecord(id) { accepted += 1 }
        }
        if generation == setupGeneration, !repaired.isEmpty { _ = await saveReceiveLedgers() }
        return accepted
    }

    private func reconsiderRefusedMacRecord(_ id: String) async -> Bool {
        guard await restoreReceiveLedgers(), let entry = failingMacRecords[id] else { return false }
        let generation = setupGeneration
        let (admitted, refusal) = await admitIncoming(entry.message)
        guard generation == setupGeneration else { return false }
        if admitted { failingMacRecords.removeValue(forKey: id) }
        else if let refusal { failingMacRecords[id]?.reason = refusal }
        return admitted
    }

    private func persistSeenMacRecords() async -> Bool {
        seenMacRecordsDirty = true
        return await saveSeenMacRecords()
    }

    func saveSeenMacRecords() async -> Bool {
        guard seenMacRecordsDirty else { return true }
        return await saveReceiveLedgers()
    }

    private func saveReceiveLedgers() async -> Bool {
        guard receiveLedgersLoaded else { return false }
        let cutoff = Date().addingTimeInterval(-CloudKitDeviceTransport.retentionWindow)
        seenMacRecords = seenMacRecords.filter { $0.value > cutoff }
        let seen = seenMacRecords
        let failing = failingMacRecords
        do {
            try await VolumeIO.run {
                try Self.writeReceiveLedger(seen, to: Self.seenMacRecordsURL)
                try Self.writeReceiveLedger(failing, to: Self.failingMacRecordsURL)
            }
            if seenMacRecords == seen { seenMacRecordsDirty = false }
            return true
        } catch {
            seenMacRecordsDirty = true
            syncStatus = "Couldn\u{2019}t save what this iPhone received from your Mac: \(error.localizedDescription). It will try again."
            return false
        }
    }

    private nonisolated static func writeReceiveLedger<Value: Encodable>(_ value: Value, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value)
        do { if try VolumeIO.contents(of: url) == data { return } }
        catch CocoaError.fileReadNoSuchFile {  }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
