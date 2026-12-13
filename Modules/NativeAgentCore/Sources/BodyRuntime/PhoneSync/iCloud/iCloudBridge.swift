import Foundation
import CryptoKit
import AppKit
import Combine
import NativeAgentShared
import PersistenceCore
import NativeAgentCore
import ProviderRouting
import OSLog
// Blueprint: | `iCloudBridge.swift` | Canonical chat ledger, regular receive beat and timed bell-first reader while the phone is open. |
@MainActor
public final class iCloudBridge: ObservableObject {
    static let pushLog = Logger(subsystem: "NativeAgent.DeviceSync", category: "push")
    enum DrainTrigger: String {
        case cloudKitPush, coalesced, repair, wake, network, beat, phoneOpen
    }
    unowned let sync: DeviceSync
    @Published public internal(set) var available: Bool = false
    @Published public internal(set) var lastSyncAt: Date?
    @Published public internal(set) var syncStatus: String = "iCloud not checked" {
        didSet {
            if accountFailure != nil, syncStatus != DeviceSyncAccountFailure.macMessage {
                syncStatus = DeviceSyncAccountFailure.macMessage
            } else if accountFailure == nil, phonePairedElsewhere, syncStatus != Self.pairedElsewhereStatus {
                syncStatus = Self.pairedElsewhereStatus
            }
        }
    }
    @Published public internal(set) var accountFailure: DeviceSyncAccountFailure? {
        didSet { refreshPhoneConnection() }
    }
    var accountFailureGeneration: UInt64 = 0
    var accountFailureReadError: String? { didSet { refreshPhoneConnection() } }
    @Published public internal(set) var phonePairedElsewhere = false {
        didSet {
            if phonePairedElsewhere != oldValue { lastPhoneForegroundAt = nil }
            refreshPhoneConnection()
        }
    }
    var phonePairingSettled = false {
        didSet { refreshPhoneConnection() }
    }
    @Published public internal(set) var phoneConnection = NAPhoneConnection(
        pairing: .init(.waiting, "Checking this Mac's pairing."),
        transport: .init(.waiting, "iCloud is not checked yet."),
        exchange: .init(.waiting, "No message from your iPhone yet."))
    @Published public internal(set) var phoneStanding = NAPhoneStanding(connected: nil, waiting: 0, approvers: 0)
    var transportRefusal: NAPhoneConnection.Fact? { didSet { refreshPhoneConnection() } }
    var pairingKeyUnreadable = false { didSet { refreshPhoneConnection() } }
    var pairingConfirmationNote: String? { didSet { refreshPhoneConnection() } }
    var lastPhoneContactAt: Date? { didSet { refreshPhoneConnection() } }
    var lastPhoneForegroundAt: Date? { didSet { readWhilePhoneOpen() } }
    var phoneOpenReadTask: Task<Void, Never>?
    var deviceReceiveBeatTask: Task<Void, Never>?
    var phoneContactReadFailure: String? { didSet { refreshPhoneConnection() } }
    let phoneContactRead = LatestRead()
    var lastPhoneRejectedAt: Date? { didSet { refreshPhoneConnection() } }
    var pairedPhonesSubscription: AnyCancellable?
    var phonePairingRecheckDue = false
    var speaksToPhone: Bool { deviceTransport != nil && phonePairingSettled && !phonePairedElsewhere }
    nonisolated static let pairedElsewhereStatus =
        "Your iPhone is paired with another Mac (or an earlier install) on this Apple Account. Choose Use my iPhone with this Mac to move it here."
    var pairingPublicationOwedKey: String {
        let root = SHA256.hash(data: Data(sync.dataRoot.standardizedFileURL.path.utf8))
        return "NativeAgent.pairing.cloudKitPublicationOwed.v1." + root.prefix(8).map { String(format: "%02x", $0) }.joined()
    }
    var messageHandler: ((BridgeMessage, ICloudPhoneRoute) async -> Bool)?
    var deviceTransport: CloudKitDeviceTransport?
    var doctorTransportHealth: ICloudBridgeHealthSnapshot.Health = .unmeasured {
        didSet { refreshPhoneConnection() }
    }
    var doctorSendFailures: [String: ICloudBridgeHealthSnapshot.Health] = [:] {
        didSet { refreshPhoneConnection() }
    }
    var doctorSendMeasured = false
    var doctorSendTransportFailure: ICloudBridgeHealthSnapshot.Health?
    var onTransportSucceeded: (() -> Void)?
    public lazy var phoneRequests = MacPhoneRequestChannel(bridge: self)
    var usesCloudKitDeviceTransport: Bool {
        isSetUp && deviceTransport != nil
    }
    var deviceDrainTask: Task<Bool, Never>?
    var deviceDrainGeneration: Int?
    var deviceDrainQueued = false
    var cloudKitPushUnavailable = false
    var deviceMetadataDrainTask: Task<Void, Never>?
    var deviceMetadataDrainQueued = false
    var deviceNetworkChanges: Task<Void, Never>?
    var deviceRetentionSweepTask: Task<Void, Never>?
    var lastPublishedProviderCatalogStatus: (pairing: Data, value: String)?
    var providerCatalogPublicationTask: Task<Bool, Never>?
    var providerCatalogPublicationQueued = false
    var lastPublishedMobileSnapshotStatus: [NAMobileSnapshotGroup: (pairing: Data, value: String)] = [:]
    var seenMessageIDs: Set<String> = []
    var seenMessageIDsOrdered: [String] = []
    nonisolated static let seenMessageIDsCap = 2000
    var inFlightIncomingMessageIDs: Set<String> = []
    var inFlightReplyIDs: Set<String> = []
    var setupTask: Task<Void, Never>?
    var setupGeneration: Int = 0
    var incomingObserverGeneration: UInt64 = 0
    var incomingObserverTask: Task<Void, Never>?
    var pendingOutcomePublications: [String: BridgeMessage] = [:]
    var outcomePublicationCursor = ""
    var incomingObserverTaskID = UUID()
    var transportSetupTask: Task<Void, Never>?
    var transportSetupTaskID = UUID()
    var isSetUp: Bool = false
    let incomingVerifier = ICloudIncomingVerifier()
    init(sync: DeviceSync) {
        self.sync = sync
        let url = ICloudSyncStatePaths.accountFailure(dataRoot: sync.dataRoot)
        Task {
            let restored = await sync.storage.perform {
                Result { try Self.loadAccountFailure(from: url) }
            }
            guard accountFailureGeneration == 0 else { return }
            switch restored {
            case .success(let failure):
                if let failure {
                    accountFailure = failure
                    syncStatus = DeviceSyncAccountFailure.macMessage
                }
            case .failure(let error):
                let message = """
                    Saved iCloud account status could not be read (\(error.localizedDescription)); restore access to icloud/account_failure.json and check \
                    Connection.
                    """
                accountFailureReadError = message
                syncStatus = message
                doctorTransportHealth = .unavailable(message)
            }
        }
        ICloudBridgeHealthReader.register(dataRoot: sync.dataRoot) { [weak self] in
            self?.doctorHealthSnapshot
        }
    }
    private var doctorHealthSnapshot: ICloudBridgeHealthSnapshot? {
        guard isSetUp || setupTask != nil else { return nil }
        let pairedPhones = try? PairedPhoneStore.pairedCountChecked(at: sync.dataRoot.appendingPathComponent("paired_phones.json"))
        let health: ICloudBridgeHealthSnapshot.Health
        if let accountFailure {
            health = .accountFailure(code: accountFailure.code, detail: accountFailure.detail)
        } else {
            health = doctorTransportHealth
        }
        var failures = doctorSendFailures
        failures["transport"] = doctorSendTransportFailure
        return .init(health: health, sendMeasured: doctorSendMeasured,
                     sendFailures: failures, pairedPhones: pairedPhones)
    }
    static func transportHealth(_ error: Error) -> ICloudBridgeHealthSnapshot.Health {
        switch error as? DeviceSyncError {
        case .unauthorized: return .signedOut
        case .notConfigured: return .notEntitled
        case .quotaExceeded: return .quotaExceeded
        case .account(let failure): return .accountFailure(code: failure.code, detail: failure.detail)
        case .pairedElsewhere: return .pairedElsewhere
        default: return .unavailable(error.localizedDescription)
        }
    }
    func recordSendResult(operation: String?, error: Error? = nil) async {
        if case .pairedElsewhere? = error as? DeviceSyncError { return }
        if (error as? DeviceSyncError)?.isSupersededStatusWrite == true { return }
        if operation != nil || error == nil { doctorSendMeasured = true }
        if let operation { doctorSendFailures[operation] = error.map(Self.transportHealth) }
        if error == nil { doctorSendTransportFailure = nil }
        else if operation == nil, let transportError = error as? DeviceSyncError {
            switch transportError {
            case .quotaExceeded, .notConfigured, .unauthorized, .transient, .underlying:
                doctorSendTransportFailure = Self.transportHealth(transportError)
            default: break
            }
        } else if operation == nil, let error = error as? DeviceSyncSendOutcomeUnknown {
            doctorSendTransportFailure = Self.transportHealth(error)
        }
        if let error, case .account(let failure) = error as? DeviceSyncError {
            await recordAccountFailure(failure)
        }
        if error == nil { onTransportSucceeded?() }
    }
    func recordSeenMessageID(_ id: String) {
        guard !seenMessageIDs.contains(id) else { return }
        seenMessageIDs.insert(id)
        seenMessageIDsOrdered.append(id)
        trimSeenMessageIDsIfNeeded()
    }
    func trimSeenMessageIDsIfNeeded() {
        while seenMessageIDsOrdered.count > Self.seenMessageIDsCap {
            let oldest = seenMessageIDsOrdered.removeFirst()
            seenMessageIDs.remove(oldest)
        }
    }
    private static let ckProcessedIDsDefaultsKey = "NativeAgent.iCloud.ckProcessedIDs.v1"
    func persistCKSeenIDs() {
        ICloudSeenIDDefaultsStore.save(
            seenMessageIDsOrdered,
            defaults: .standard,
            key: Self.ckProcessedIDsDefaultsKey,
            cap: Self.seenMessageIDsCap
        )
    }
    @discardableResult
    func loadCKSeenIDs() -> Bool {
        let ckIDs: [String]
        do {
            ckIDs = try ICloudSeenIDDefaultsStore.load(defaults: .standard,
                key: Self.ckProcessedIDsDefaultsKey, cap: Self.seenMessageIDsCap)
        } catch {
            available = false
            syncStatus = """
                The phone message replay window could not be read. Restore NativeAgent.iCloud.ckProcessedIDs.v1 in this app's preferences, then reconnect \
                the phone.
                """
            doctorTransportHealth = .unavailable(syncStatus)
            return false
        }
        for id in ckIDs where seenMessageIDs.insert(id).inserted {
            seenMessageIDsOrdered.append(id)
        }
        trimSeenMessageIDsIfNeeded()
        return true
    }
    public func tearDown() {
        phoneOpenReadTask?.cancel()
        deviceReceiveBeatTask?.cancel()
        isSetUp = false
        phoneRequests.stop()
        setupTask?.cancel()
        setupTask = nil
        setupGeneration += 1
        incomingObserverGeneration &+= 1
        incomingObserverTask?.cancel()
        transportSetupTask?.cancel()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        deviceNetworkChanges?.cancel()
        deviceNetworkChanges = nil
        deviceMetadataDrainTask?.cancel()
        cloudKitPushUnavailable = false
        messageHandler = nil
        deviceTransport = nil
        phonePairingSettled = false
        phonePairedElsewhere = false
        phonePairingRecheckDue = false
        lastPublishedProviderCatalogStatus = nil
        providerCatalogPublicationQueued = false
        lastPublishedMobileSnapshotStatus = [:]
        deviceDrainQueued = false
        deviceMetadataDrainQueued = false
        deviceRetentionSweepTask?.cancel()
        isSetUp = false
        sync.engine.stop()
    }
}
