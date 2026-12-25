import Foundation
import AppKit
import Combine
import NativeAgentShared
import PersistenceCore
import NativeAgentCore
import ProviderRouting
import OSLog
import Network
import DeskCore
// Blueprint: | `iCloudBridge+Pairing.swift` | Exact-item reconciliation gates signing; account claims and phone connection facts. |

extension iCloudBridge {
    @discardableResult
    public func publishPairingSecret(_ secret: Data) async -> Bool {
        let generation = setupGeneration
        guard await publishPairing(secret), generation == setupGeneration, deviceTransport?.holdsPairing == true else { return false }
        notePairingHeld()
        return true
    }

    public func owePairingPublication(_ owed: Bool) {
        if owed {
            UserDefaults.standard.set(true, forKey: pairingPublicationOwedKey)
        } else {
            UserDefaults.standard.removeObject(forKey: pairingPublicationOwedKey)
        }
        refreshPhoneConnection()
    }

    public var pairingPublicationOwed: Bool {
        UserDefaults.standard.bool(forKey: pairingPublicationOwedKey)
    }

    private func pairingSecretForPublication() async throws -> Data {
        let owed = pairingPublicationOwed
        let secret = try await sync.storage.perform {
            try owed ? PairingSecret.requireExistingSecret() : PairingSecret.loadOrGenerateSecret()
        }
        if sync.engine.pairingSecretRotation == .awaitingVerification {
            await sync.engine.finishPairingSecretRotation(with: secret)
            nativeLog("[PairingBootstrap] Reconciled pairing rotation from the exact existing Keychain item; pairing publication remains owed")
        }
        return secret
    }

    private func publishPairing(_ secret: Data) async -> Bool {
        guard let deviceTransport else { return false }
        let published = await PairingSecret.publishMaterial(secret, to: deviceTransport)
        await recordSendResult(operation: "pairing", error: published ? nil :
            DeviceSyncError.underlying(message: "Pairing publication failed; check the Mac pairing key and iCloud."))
        if published { owePairingPublication(false) }
        return published
    }

    @discardableResult
    public func claimPhonePairing() async -> (any Error)? {
        guard let transport = deviceTransport, sync.engine.pairingSecretRotation != .writing else { return nil }
        let generation = setupGeneration
        let accountGeneration = accountFailureGeneration
        let secret: Data
        do {
            secret = try await pairingSecretForPublication()
        } catch {
            nativeLog("[PairingBootstrap] Pairing unavailable; refusing device claim: \(error.localizedDescription)")
            pairingKeyUnreadable = true
            await recordSendResult(operation: "pairing", error:
                DeviceSyncError.underlying(message: "Pairing publication failed; check the Mac pairing key and iCloud."))
            syncStatus = "iPhone pairing unavailable — check the Mac pairing key and iCloud"
            return error
        }
        pairingKeyUnreadable = false
        if pairingPublicationOwed {
            guard await publishPairing(secret) else { return nil }
        } else {
            do {
                try await transport.claimPairing(secret: secret)
                await recordSendResult(operation: "pairing")
            } catch {
                await recordSendResult(operation: "pairing", error: error)
                syncStatus = "The iPhone pairing record could not be read: \(error.localizedDescription)"
                return error
            }
        }
        guard generation == setupGeneration else { return nil }
        if accountFailure != nil, accountGeneration == accountFailureGeneration { await clearAccountFailure() }
        guard generation == setupGeneration else { return nil }
        if transport.holdsPairing {
            notePairingHeld()
        } else if transport.pairingHeldElsewhere {
            notePairedElsewhere()
        }
        return nil
    }

    @discardableResult
    public func usePhoneHere() async -> Bool {
        guard deviceTransport != nil, sync.engine.pairingSecretRotation != .writing else { return false }
        do {
            let secret = try await pairingSecretForPublication()
            pairingKeyUnreadable = false
            return await publishPairingSecret(secret)
        } catch {
            pairingKeyUnreadable = true
            nativeLog("[PairingBootstrap] Pairing unavailable; refusing move here: \(error.localizedDescription)")
            return false
        }
    }

    private func notePairingHeld() {
        let wasSpeaking = speaksToPhone
        let wasElsewhere = phonePairedElsewhere
        phonePairingSettled = true
        phonePairedElsewhere = false
        Task { await sync.zone.wake() }
        deliverOwedPairingConfirmations()
        guard !wasSpeaking else { return }
        lastPublishedProviderCatalogStatus = nil
        lastPublishedMobileSnapshotStatus.removeAll()
        if wasElsewhere {
            syncStatus = "I’m waiting to hear from your iPhone on this Mac."
            doctorTransportHealth = .unmeasured
        }
        Task {
            _ = await self.publishProviderCatalogStatus()
            await self.sync.engine.republishPhonePages()
        }
    }

    var zoneRefusal: DeviceSyncError {
        if phonePairedElsewhere { return .pairedElsewhere }
        return deviceTransport == nil ? .notConfigured
            : .transient(message: "This Mac has not read yet whether it holds the iPhone pairing.")
    }

    private func notePairedElsewhere() {
        phonePairingSettled = true
        phonePairedElsewhere = true
        syncStatus = Self.pairedElsewhereStatus
        doctorTransportHealth = .pairedElsewhere
        doctorSendTransportFailure = nil
        doctorSendFailures.removeAll()
        recordTransportOrgansOff("the iPhone is paired with another Mac")
    }

    func deliverOwedPairingConfirmations() {
        guard speaksToPhone, sync.pairedPhones.phones.contains(where: \.confirmationOwed) else { return }
        let generation = setupGeneration
        Task {
            guard let rows = await sync.pairedPhones.checkedPhones() else { return }
            for phone in rows where phone.confirmationOwed {
                guard isSetUp, generation == setupGeneration, speaksToPhone else { return }
                do {
                    _ = try await sendChatMessage(text: "This Mac accepted the pairing.", metadata: [
                        "kind": NAPairingConfirmation.messageKind, NAPairingConfirmation.deviceField: phone.id,
                        NAPairingConfirmation.acceptanceField: phone.acceptance ?? "",
                    ])
                    pairingConfirmationNote = """
                        This Mac sent its acceptance at \(Date().formatted(date: .omitted, time: .shortened)); the iPhone confirms when its app \
                        next reads iCloud.
                        """
                } catch {
                    pairingConfirmationNote = """
                        This Mac's acceptance could not be sent to the iPhone: \(error.localizedDescription) It goes again when the iPhone is \
                        next heard from.
                        """
                    nativeLog("[PairingBootstrap] Pairing confirmation for %@ stays owed until the phone is next heard from: %@",
                              phone.id, error.localizedDescription)
                }
            }
        }
    }

    func hearPhone(_ device: String, isLooking: Bool, conversation: String?, session: String?, isPress: Bool, at writtenAt: Date) {
        advancePhoneContact(min(writtenAt, Date()))
        if sync.phonesLooking.hear(device, isLooking: isLooking, conversation: conversation, session: session, isPress: isPress, at: writtenAt) {
            Task { await sync.engine.writeSnapshots(forceHeavy: true) }
            Task { await publishProviderCatalogStatus() }
            Task { await sync.zone.phoneLooks() }
        }
        deliverOwedPairingConfirmations()
    }

    func recordPhoneContact(
        eventID: String, channel: SignedPeerEvidence.Channel, peerCreatedAt: Date, isCurrent: @escaping @MainActor @Sendable () -> Bool
    ) async -> Bool {
        deliverOwedPairingConfirmations()
        do {
            let evidence = try await SignedPeerEvidenceStore.record(
                eventID: eventID, channel: channel, peerCreatedAt: peerCreatedAt, dataRoot: sync.dataRoot)
            guard isCurrent() else { return false }
            phoneContactRead.write {
                advancePhoneContact(evidence.contactAt)
                phoneContactReadFailure = nil
            }
        } catch {
            nativeLog("[iCloudBridge] could not persist signed peer evidence for %@: %@", eventID, error.localizedDescription)
            guard isCurrent() else { return false }
            phoneContactRead.write { phoneContactReadFailure = error.localizedDescription }
        }
        return true
    }

    private func advancePhoneContact(_ contact: Date) {
        if contact > (lastPhoneContactAt ?? .distantPast) { lastPhoneContactAt = contact }
    }

    func standing(of rows: [PairedPhoneStore.Phone]) -> NAPhoneStanding {
        let live = rows.filter { $0.status != .removed }
        let connected: Bool? = phoneContactReadFailure != nil ? nil : lastPhoneContactAt != nil ? true : nil
        var standing = NAPhoneStanding(connected: connected, waiting: live.filter { $0.status == .pending }.count,
                                       approvers: live.filter { $0.status == .paired && !$0.confirmationOwed }.count,
                                       confirming: live.filter(\.confirmationOwed).count)
        if phonePairedElsewhere { standing.pairedElsewhere = true }
        return standing
    }

    func refreshPhoneConnection() {
        let current = standing(of: sync.pairedPhones.phones)
        if current != phoneStanding { phoneStanding = current }
        let next = NAPhoneConnection(pairing: phonePairingFact, transport: phoneTransportFact, exchange: phoneExchangeFact)
        if next != phoneConnection { phoneConnection = next }
    }

    var phoneRequestBlocker: String? {
        let connection = NAPhoneConnection(pairing: phonePairingFact, transport: phoneTransportFact, exchange: phoneExchangeFact)
        let fact = connection.headline
        if fact.state != .holds {
            return fact.line + (fact.lever.map { " " + $0 } ?? "")
        }
        guard !sync.phonesLooking.isAny else { return nil }
        return "This Mac has not heard that NativeAgent is open on your iPhone. \(fact.line) Open NativeAgent on the iPhone."
    }

    var phoneAskBlocker: String? {
        let pairing = phonePairingFact, transport = phoneTransportFact
        let blocking = pairing.state != .holds ? pairing : transport.state == .broken ? transport : nil
        return blocking.map { fact in fact.line + (fact.lever.map { " " + $0 } ?? "") }
    }

    private var phonePairingFact: NAPhoneConnection.Fact {
        if pairingKeyUnreadable {
            return .init(.broken, "This Mac's pairing key can't be read.", owner: .personOnMac,
                         lever: "Open Connectors → iPhone → Pairing key, choose Regenerate and confirm, then pair the iPhone again.")
        }
        if deviceTransport != nil, pairingPublicationOwed {
            return .init(.waiting, "This Mac's new pairing key is waiting for iCloud to take it.", owner: .network,
                         lever: "Keep this Mac online with NativeAgent open; it publishes the key on its own.")
        }
        if phonePairedElsewhere {
            return .init(.waiting, phoneStanding.line,
                         owner: .personOnMac,
                         lever: "To move here, choose Connectors → iPhone → Use my iPhone with this Mac.")
        }
        if phoneStanding.waiting > 0 {
            return .init(.waiting, phoneStanding.line, owner: .personOnMac,
                         lever: NAPairingConfirmation.pending)
        }
        if phoneStanding.confirming > 0 {
            return .init(.waiting, pairingConfirmationNote.map { phoneStanding.line + " " + $0 } ?? phoneStanding.line, owner: .personOnPhone,
                         lever: "Open NativeAgent on your iPhone; it confirms on its own as soon as it hears from this Mac.")
        }
        guard phoneStanding.canApprove else {
            return .init(.waiting, phoneStanding.line, owner: .personOnPhone,
                         lever: NAPairingConfirmation.start)
        }
        if deviceTransport != nil, !phonePairingSettled {
            return .init(.waiting, "Paired; checking in iCloud that this Mac still holds the pairing.")
        }
        return .init(.holds, phoneStanding.line)
    }

    private var phoneTransportFact: NAPhoneConnection.Fact {
        if let accountFailureReadError {
            return .init(.broken, accountFailureReadError, owner: .builder,
                         lever: "Restore access to icloud/account_failure.json, then check Connection.")
        }
        if accountFailure != nil {
            return .init(.broken, "iCloud sign-in needs attention on this Mac.", owner: .iCloudAccount,
                         lever: "Open System Settings → Apple Account and finish signing in to iCloud.")
        }
        if deviceTransport == nil, let transportRefusal { return transportRefusal }
        if isPushDown {
            return .init(.broken, "CloudKit cannot wake this Mac for phone messages.", owner: .builder,
                         lever: "Repair APNs registration and CloudKit subscriptions. Open Connection to refresh explicitly meanwhile.")
        }
        let carrier = "CloudKit"
        switch doctorTransportHealth {
        case .available, .pairedElsewhere:
            guard doctorSendFailures.isEmpty else {
                return .init(.waiting, "\(carrier) is up; some deliveries to the iPhone are waiting to resend.", owner: .network,
                             lever: "Keep this Mac online with NativeAgent open; it resends on its own.")
            }
            return .init(.holds, "CloudKit carries their messages and wakes the iPhone by push; the iPhone also reads iCloud whenever its app opens.")
        case .unmeasured:
            return .init(.waiting, "\(carrier) is starting; not measured yet.")
        case .signedOut:
            return .init(.broken, "This Mac is not signed in to iCloud.", owner: .iCloudAccount,
                         lever: "Open System Settings → Apple Account and sign in.")
        case .notEntitled:
            return .init(.broken, "This build is not signed to use iCloud for the phone.", owner: .builder,
                         lever: "Install a signed NativeAgent build.")
        case .quotaExceeded:
            return .init(.broken, "iCloud storage is full.", owner: .iCloudAccount,
                         lever: "Free iCloud storage in System Settings → Apple Account → iCloud.")
        case .accountFailure(_, let detail):
            return .init(.broken, "iCloud turned this Mac away: \(detail)", owner: .iCloudAccount,
                         lever: "Open System Settings → Apple Account and check iCloud.")
        case .unavailable(let reason):
            return .init(.waiting, "\(carrier)'s last receive failed: \(reason)", owner: .network,
                         lever: "Check this Mac's internet connection; NativeAgent retries on its own.")
        }
    }

    private var phoneExchangeFact: NAPhoneConnection.Fact {
        if let phoneContactReadFailure {
            return .init(.waiting, "Saved phone contact evidence is unavailable: \(phoneContactReadFailure)",
                         owner: .builder, lever: "Repair mobile/signed_peer_evidence.json while preserving its contents, then reconnect.")
        }
        if let failure = sync.engine.syncError {
            return .init(.waiting, "Phone sync needs attention: \(failure)", owner: .builder,
                         lever: "Repair the named storage or iCloud cause in Diagnostics, then refresh the phone connection.")
        }
        guard let contact = lastPhoneContactAt else {
            return .init(.waiting, "No message from your iPhone yet.", owner: .personOnPhone,
                         lever: "Send a message from NativeAgent on your iPhone.")
        }
        return .init(.holds, "Last message from your iPhone: \(contact.formatted(date: .abbreviated, time: .shortened)).")
    }

}
