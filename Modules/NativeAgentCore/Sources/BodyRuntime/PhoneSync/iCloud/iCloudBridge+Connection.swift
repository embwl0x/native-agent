import Foundation
import CryptoKit
import AppKit
import Combine
import NativeAgentShared
import PersistenceCore
import NativeAgentCore
import ProviderRouting
import OSLog
import DeskCore
// Blueprint: | `iCloudBridge+Connection.swift` | Checked CloudKit/account setup; a push, a wake and a regained network read the conversation at once; a phone's own signed word says it is looking. |
extension iCloudBridge {
    public func setup() {
        guard !isSetUp else { return }
        isSetUp = true
        if pairedPhonesSubscription == nil {
            pairedPhonesSubscription = sync.pairedPhones.$phones.sink { [weak self] phones in
                Task { @MainActor in
                    guard let self else { return }
                    self.sync.phonesLooking.know(phones)
                    self.refreshPhoneConnection()
                    if phones.contains(where: \.confirmationOwed) { self.deliverOwedPairingConfirmations() }
                    await self.sync.zone.wake()
                }
            }
        }
        doctorTransportHealth = .unmeasured
        doctorSendTransportFailure = nil
        doctorSendFailures.removeAll()
        doctorSendMeasured = false
        syncStatus = "iCloud connecting…"
        setupTask?.cancel()
        setupGeneration += 1
        sync.phonesLooking.forget()
        let generation = setupGeneration
        setupTask = Task {
            let root = sync.dataRoot
            await phoneContactRead.read({
                await sync.storage.perform { Result<Date?, Error> { try SignedPeerEvidenceStore.load(dataRoot: root)?.contactAt } }
            }, publish: { result in
                guard generation == setupGeneration, isSetUp else { return }
                switch result {
                case .success(let contact):
                    if let contact, contact > (lastPhoneContactAt ?? .distantPast) { lastPhoneContactAt = contact }
                    phoneContactReadFailure = nil
                case .failure(let error): phoneContactReadFailure = error.localizedDescription
                }
            })
            guard generation == setupGeneration, isSetUp, !Task.isCancelled else { return }
            configureDeviceTransportIfAvailable()
            guard deviceTransport != nil else {
                available = false
                syncStatus = transportRefusal?.line ?? "CloudKit transport unavailable — repair this app's iCloud signing and container configuration."
                doctorTransportHealth = .unavailable(syncStatus)
                return
            }
            let failure = await sync.engine.start()
            guard generation == setupGeneration, isSetUp, !Task.isCancelled else { return }
            if let failure { syncStatus = failure }
        }
    }
    func notePublication(_ failures: [NAMobileSnapshotGroup: DeviceSyncError]?) {
        guard accountFailure == nil, !phonePairedElsewhere else { return }
        guard let failures else { syncStatus = "CloudKit publication unconfirmed"; return }
        syncStatus = failures.min(by: { $0.key.rawValue < $1.key.rawValue }).map {
            "CloudKit did not accept the phone's \($0.key.rawValue) snapshot: \($0.value.localizedDescription)"
        } ?? "CloudKit accepted the requested snapshots"
    }
    private func configureDeviceTransportIfAvailable() {
        guard deviceTransport == nil else { return }
        let transport: CloudKitDeviceTransport
        do {
            transport = try DeviceSyncTransportResolver.makeCloudKitTransport(
                role: .mac, containerIdentifier: NativeAgentICloudBridgeConstants.containerID)
        } catch {
            recordTransportOrgansOff("CloudKit transport unavailable")
            transportRefusal = .init(.broken, error.localizedDescription, owner: .builder,
                lever: "Install a NativeAgent build configured and signed for its CloudKit container.")
            return
        }
        transportRefusal = nil
        deviceTransport = transport
        startDeviceReceiveBeat()
        OrganPulse.recordStarting("presence_beat", cadence: NAMacPresence.beat)
        transport.observeAccountFailures { [weak self] failure in
            await self?.recordAccountFailure(failure)
        }
        available = true
        syncStatus = "CloudKit connecting…"
        nativeLog("[iCloudBridge] device transport: CloudKit ACTIVE (role=mac)")
        let generation = setupGeneration
        let previous = transportSetupTask
        previous?.cancel()
        let taskID = UUID()
        transportSetupTaskID = taskID
        transportSetupTask = Task {
            defer { if transportSetupTaskID == taskID { transportSetupTask = nil } }
            await previous?.value
            guard !Task.isCancelled, isSetUp, generation == setupGeneration else { return }
            await claimPhonePairing()
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(deviceDidWake),
            name: NSWorkspace.didWakeNotification, object: nil)
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(deviceActivityChanged), name: name, object: nil)
        }
        let paths = NetworkSense.changes
        deviceNetworkChanges = Task { [weak self] in
            var receivedState = false
            for await up in paths {
                guard let self, !Task.isCancelled, self.isSetUp,
                      self.setupGeneration == generation else { return }
                let regained = receivedState && up
                receivedState = true
                if regained { await self.reconnectPhone() }
            }
        }
        NSApplication.shared.registerForRemoteNotifications(matching: [])
    }
    @objc private func deviceDidWake() {
        macWord = .here
        Task { await reconnectPhone() }
    }
    private func reconnectPhone() async {
        await claimPhonePairing()
        if speaksToPhone { sync.engine.requestPresencePublication() }
    }
    @objc private func deviceActivityChanged() {
        sync.engine.requestPresencePublication()
    }
    func acceptPhoneForegroundPresence(_ value: String, writtenAt: Date?, originatingPairing: Data, device: String, isLooking: Bool,
                                       isPress: Bool) async -> Bool {
        let generation = setupGeneration
        guard isSetUp, !phonePairedElsewhere else { return false }
        let secret: Data
        do {
            secret = try await sync.storage.perform { try PairingSecret.requireExistingSecret() }
        } catch {
            guard isSetUp, generation == setupGeneration else { return false }
            pairingKeyUnreadable = true
            syncStatus = "Phone contact could not check the Mac pairing key: \(error.localizedDescription). Repair the pairing key."
            refreshPhoneConnection()
            return false
        }
        guard isSetUp, generation == setupGeneration, !phonePairedElsewhere, secret == originatingPairing else { return false }
        let contact: (at: Date, conversation: String?, session: String?)
        do {
            let root = sync.dataRoot
            contact = try await sync.storage.perform {
                let presence = try NAPhoneForegroundPresence.read(value: value, writtenAt: writtenAt, secret: secret)
                do { try PhoneSenseHistory.confirmSetup(presence.facts, dataRoot: root) }
                catch { nativeLog("[iCloudBridge] phone sense setup check was not kept: %@", error.localizedDescription) }
                return (presence.at, presence.facts[KnownWord.conversationKey], presence.facts[NAPhoneForegroundPresence.sessionKey])
            }
        } catch {
            guard isSetUp, generation == setupGeneration else { return false }
            syncStatus = "Phone contact could not be read: \(error.localizedDescription). Repair the signed phone contact."
            return false
        }
        guard isSetUp, generation == setupGeneration, !phonePairedElsewhere else { return false }
        hearPhone(device, isLooking: isLooking, conversation: contact.conversation, session: contact.session, isPress: isPress, at: contact.at)
        return true
    }
    var deviceReceiveNote: String {
        isPushDown ? "push unavailable — repair APNs registration; incoming reads continue independently" : ""
    }
    func recordTransportOrgansOff(_ reason: String) {
        for organ in ["icloud_drain", "presence_beat"] { OrganPulse.recordOff(organ, because: reason) }
    }
    public func cloudKitPushRegistrationSucceeded() {
        Self.pushLog.notice("APNs registration succeeded")
    }
    public func cloudKitPushRegistrationFailed(_ error: Error) async {
        Self.pushLog.error("APNs registration failed: \(error.localizedDescription, privacy: .private)")
        guard deviceTransport != nil else { return }
        syncStatus = """
            CloudKit receive wake registration failed: \(error.localizedDescription). Repair APNs registration; open Connection to refresh explicitly.
            """
        nativeLog("[iCloudBridge] CloudKit push unavailable; repair APNs registration to restore receive wakes")
        await recordCloudKitPushUnavailable()
    }
    func recordCloudKitPushUnavailable() async {
        isPushRefused = true
        OrganPulse.record("icloud_drain", .held, note: deviceReceiveNote)
    }
    func noteWatch(_ failure: String?) {
        watchFailure = failure
        if failure != nil { OrganPulse.record("icloud_drain", .held, note: deviceReceiveNote) }
    }
    public func recognizesCloudKitRemoteNotification(_ userInfo: [AnyHashable: Any]) -> Bool {
        let recognized = CloudKitDeviceTransport.isDeviceSyncNotification(userInfo)
        if CloudKitDeviceTransport.isPairingNotification(userInfo) { phonePairingRecheckDue = true }
        Self.pushLog.notice("Remote notification received deviceSync=\(recognized)")
        return recognized
    }
    public func handleCloudKitPushWake(_ userInfo: [AnyHashable: Any]) async {
        let generation = setupGeneration
        if phonePairingRecheckDue || !phonePairingSettled {
            phonePairingRecheckDue = false
            await claimPhonePairing()
        }
        guard isSetUp, generation == setupGeneration, !phonePairedElsewhere else { return }
        guard CloudKitDeviceTransport.isConversationNotification(userInfo) else { return }
        isPushRefused = false
        await sync.zone.wake("read")
    }
}
