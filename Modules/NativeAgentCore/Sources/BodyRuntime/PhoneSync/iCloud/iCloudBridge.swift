import Foundation
import CryptoKit
import AppKit
import Combine
import NativeAgentShared
import PersistenceCore
import NativeAgentCore
import ProviderRouting
import OSLog
// Blueprint: | `iCloudBridge.swift` | The phone link as one published state: account, pairing, what the last read of the conversation said and what each send came to |
@MainActor
public final class iCloudBridge: ObservableObject {
    static let pushLog = Logger(subsystem: "NativeAgent.DeviceSync", category: "push")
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
            if phonePairedElsewhere != oldValue {
                sync.phonesLooking.forget()
                Task { [root = sync.dataRoot] in await WaitingList.at(root).changed(.phone) }
            }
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
    var deviceReceiveBeatTask: Task<Void, Never>?
    var phoneContactReadFailure: String? { didSet { refreshPhoneConnection() } }
    let phoneContactRead = LatestRead()
    var pairedPhonesSubscription: AnyCancellable?
    var phonePairingRecheckDue = false
    var macWord = NAMacPresence.Word.here
    var zoneTransport: CloudKitDeviceTransport? { speaksToPhone ? deviceTransport : nil }
    var speaksToPhone: Bool { deviceTransport != nil && phonePairingSettled && !phonePairedElsewhere }
    nonisolated static let pairedElsewhereStatus =
        NAPhoneStanding.elsewhere + " Choose Use my iPhone with this Mac to move it here."
    var pairingPublicationOwedKey: String {
        let root = SHA256.hash(data: Data(sync.dataRoot.standardizedFileURL.path.utf8))
        return "NativeAgent.pairing.cloudKitPublicationOwed.v1." + SHA256Hex.encode(root.prefix(8))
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
    public lazy var phoneRequests = MacPhoneRequestChannel(bridge: self)
    var usesCloudKitDeviceTransport: Bool {
        isSetUp && deviceTransport != nil
    }
    var isPushRefused = false { didSet { refreshPhoneConnection() } }
    var watchFailure: String? { didSet { refreshPhoneConnection() } }
    var isPushDown: Bool { isPushRefused || watchFailure != nil }
    var lastReadPulseAt: Date?
    var deviceNetworkChanges: Task<Void, Never>?
    var deviceRetentionSweepTask: Task<Void, Never>?
    var lastPublishedProviderCatalogStatus: (pairing: Data, value: String)?
    var providerCatalogPublicationTask: Task<Bool, Never>?
    var providerCatalogPublicationQueued = false
    var lastPublishedMobileSnapshotStatus: [NAMobileSnapshotGroup: (pairing: Data, value: String)] = [:]
    var inFlightIncomingMessageIDs: Set<String> = []
    var takenInFlight: [String: String] = [:]
    let phoneArrivals = PhoneArrivalOrder()
    var inFlightReplyIDs: Set<String> = []
    var setupTask: Task<Void, Never>?
    var setupGeneration: Int = 0
    var pendingOutcomePublications: [String: BridgeMessage] = [:]
    var outcomePublicationCursor = ""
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
    }
    public func tearDown() {
        deviceReceiveBeatTask?.cancel()
        isSetUp = false
        phoneRequests.stop()
        setupTask?.cancel()
        setupTask = nil
        setupGeneration += 1
        transportSetupTask?.cancel()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        deviceNetworkChanges?.cancel()
        deviceNetworkChanges = nil
        isPushRefused = false
        watchFailure = nil
        lastReadPulseAt = nil
        messageHandler = nil
        deviceTransport = nil
        phonePairingSettled = false
        phonePairedElsewhere = false
        phonePairingRecheckDue = false
        lastPublishedProviderCatalogStatus = nil
        providerCatalogPublicationQueued = false
        lastPublishedMobileSnapshotStatus = [:]
        deviceRetentionSweepTask?.cancel()
        isSetUp = false
        sync.engine.stop()
    }
}
