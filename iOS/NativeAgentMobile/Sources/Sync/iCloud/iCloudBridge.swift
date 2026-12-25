import Foundation
import Observation
import OSLog
import NativeAgentShared
import UIKit
import CloudKit
// Blueprint: | `iCloudBridge.swift` | This phone's side of the link: what the Mac's letters bring, each proved by the pairing key and handed to its owner, and the account's standing |

@MainActor
@Observable
final class iCloudBridge {
    static let shared = iCloudBridge()

    private(set) var lastMacConfirmationAt: Date?

    func recordMacConfirmation(at timestamp: Date) {
        guard timestamp > (lastMacConfirmationAt ?? .distantPast) else { return }
        lastMacConfirmationAt = timestamp
    }

    struct MacPairingKeyReading: Equatable {
        let recordKey: Data?
        let phoneKey: Data
        let failure: String?

        func isCurrent(_ held: Data?) -> Bool { failure == nil && recordKey != nil && recordKey == phoneKey && phoneKey == held }
    }
    let pairingReads = LatestRead()
    var macPairingKey: MacPairingKeyReading?
    var pairingKeyRead: PairingKeyRead?

    @ObservationIgnored let presenceRead = LatestRead()
    private var presence: (at: Date, word: NAMacPresence.Word)?
    var macWord: NAMacPresence.Word {
        guard let presence, presence.at == lastMacConfirmationAt else { return .here }
        return presence.word
    }

    func recordMacPresence(_ presence: (at: Date, word: NAMacPresence.Word)) {
        guard presence.at > (self.presence?.at ?? .distantPast) else { return }
        self.presence = presence
        recordMacConfirmation(at: presence.at)
    }

    func clearMacConfirmationForConnectionRepair() {
        lastMacConfirmationAt = nil
        presenceRead.write { presence = nil }
    }
    func syncDidSucceed() {
        PhoneRequests.shared.syncDidSucceed()
        Task { await PhonePlaces.shared.publish() }
    }

    var accountFailure: DeviceSyncAccountFailure?
    @ObservationIgnored private(set) var accountFailureGeneration: UInt64 = 0

    func recordAccountFailure(_ failure: DeviceSyncAccountFailure) {
        accountFailureGeneration &+= 1
        accountFailure = failure
    }

    var deviceTransport: CloudKitDeviceTransport?
    var usesCloudKitDeviceTransport: Bool { deviceTransport != nil }
    @ObservationIgnored var onTransportSucceeded: (() -> Void)?
    @ObservationIgnored var onAccountRecovered: (() -> Void)?
    var isRefreshing = false
    @ObservationIgnored var isRefreshOwed = false
    @ObservationIgnored var foregroundReceiveTask: Task<Void, Never>?
    @ObservationIgnored var foregroundPresenceTask: Task<Void, Never>?
    @ObservationIgnored var foregroundReceiveID: UUID?
    @ObservationIgnored var foregroundPresenceID: UUID?
    @ObservationIgnored var foregroundCatchUpTask: Task<Void, Never>?
    @ObservationIgnored var longRead: Task<DeviceSyncDrainResult, Never>?
    @ObservationIgnored var longReadFailure: DeviceSyncDrainResult?
    @ObservationIgnored var deviceIncomingSetupTask: Task<Void, Never>?
    @ObservationIgnored private(set) var setupGeneration = 0

    @ObservationIgnored weak var pairingStore: PairingStore?

    private init() {}

    func setup() {
        guard deviceTransport == nil else { return }
        setupGeneration += 1
        NotificationCenter.default.removeObserver(self, name: .CKAccountChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(cloudKitAccountDidChange(_:)), name: .CKAccountChanged, object: nil)

        do { try configureDeviceTransportIfAvailable() }
        catch {
            pairingKeyRead = .installation
            NSLog("[iCloudBridge] CloudKit unavailable: %@", error.localizedDescription)
        }
    }

    var pairingSecretForPhoneRequests: Data? { pairingStore?.iCloudPairingSecret }

    @discardableResult
    func pollIncomingNow(recovery: DeviceSyncRecovery = .init()) async -> Bool {
        guard recovery.isActive, deviceTransport != nil else { return false }
        return await drainDeviceTransport(recovery: recovery)
    }

    func take(_ msg: BridgeMessage) async -> Bool {
        let generation = setupGeneration
        guard let pairingStore, !pairingStore.isRepairingConnection, let secret = pairingStore.iCloudPairingSecret else { return false }
        let isProved = await Self.verifyReply(msg, secret: secret)
        guard isCurrent(generation, secret) else { return false }
        guard isProved else {
            NSLog("[iCloudBridge] passed letter %@ kind=%@: its signature does not hold", msg.id, msg.metadata?["kind"] ?? "-")
            return true
        }
        recordMacConfirmation(at: msg.timestamp)
        return await dispatchIncoming(msg, secret: secret, generation: generation) { reason in
            NSLog("[iCloudBridge] letter %@ kind=%@ waits: %@", msg.id, msg.metadata?["kind"] ?? "-", reason)
            return false
        } && generation == setupGeneration
    }

    private func isCurrent(_ generation: Int, _ secret: Data) -> Bool {
        generation == setupGeneration && pairingStore?.iCloudPairingSecret == secret && pairingStore?.isRepairingConnection != true
    }

    private func dispatchIncoming(_ msg: BridgeMessage, secret: Data, generation: Int, refuse: (String) -> Bool) async -> Bool {
        let kind = msg.metadata?["kind"]
        if kind == PhoneRequest.messageKind {
            guard await PhoneRequests.shared.accept(msg, secret: secret) else { return refuse("the phone request was not accepted") }
        } else if kind == "icloud_action_response" {
            guard let actionID = msg.correlationID,
                  await iCloudSyncEngine.shared.persistCloudKitActionResponse(
                    msg.text,
                    actionID: actionID
                  ) else {
                return refuse("its action response could not be saved")
            }
        } else if kind == "notification" {
            guard await NativeAgentBridgeNotificationScheduler.schedule(msg) else { return refuse("its notification receipt was not handed to the Mac") }
        } else if kind == NAPairingConfirmation.messageKind {
            guard let pairingStore else { return false }
            do {
                _ = try await pairingStore.receiveConfirmation(msg, secret: secret) {
                    generation == setupGeneration && self.pairingStore === pairingStore
                }
            } catch {
                guard generation == setupGeneration else { return false }
                return refuse("its pairing confirmation could not be checked or saved: \(error.localizedDescription)")
            }
        } else if let words = KnownWord.words(in: msg) {
            await KnownAlerts.withdraw(words)
        }
        guard generation == setupGeneration else { return false }
        if kind == "icloud_action_response" || kind == "notification" { syncDidSucceed() }
        return true
    }

    static func verifyReply(
        _ message: BridgeMessage,
        secret: Data
    ) async -> Bool {
        guard message.sender == "mac" else { return false }
        return await Task.detached(priority: .userInitiated, operation: { message.verifySignature(secret: secret) }).value
    }

    func tearDown() {
        setupGeneration += 1
        stopForegroundReceiving()
        deviceIncomingSetupTask?.cancel()
        deviceIncomingSetupTask = nil
        longRead?.cancel()
        longRead = nil
        longReadFailure = nil
        NotificationCenter.default.removeObserver(self)
        deviceTransport = nil
        isRefreshing = false
        isRefreshOwed = false
        pairingKeyRead = nil
        accountFailureGeneration &+= 1
        accountFailure = nil
        iCloudSyncEngine.shared.tearDown()
    }
}
