import Foundation
import CryptoKit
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
    /// Publish atomic rotation readback directly so a second read cannot change the authority decision.
    @discardableResult
    public func publishPairingSecret(_ secret: Data) async -> Bool {
        let generation = setupGeneration
        guard await publishPairing(secret), generation == setupGeneration else { return false }
        notePairingHeld()
        return true
    }

    /// Keep key publication owed until the account accepts it, so interrupted rotation cannot look like another Mac's claim. Failed user-requested moves
    /// remain explicit errors, never standing claims.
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

    /// Claim only a free or self-held account record; another Mac keeps the phone until the user explicitly moves it here.
    public func claimPhonePairing() async {
        guard let transport = deviceTransport, sync.engine.pairingSecretRotation != .writing else { return }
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
            return
        }
        pairingKeyUnreadable = false
        let held: Bool?
        if pairingPublicationOwed {
            held = await publishPairing(secret) ? true : nil
        } else {
            do {
                held = try await transport.claimPairing(secret: secret)
                await recordSendResult(operation: "pairing")
            } catch {
                await recordSendResult(operation: "pairing", error: error)
                syncStatus = "The iPhone pairing record could not be read: \(error.localizedDescription)"
                return
            }
        }
        guard generation == setupGeneration, let held else { return }
        if accountFailure != nil, accountGeneration == accountFailureGeneration { await clearAccountFailure() }
        if held {
            notePairingHeld()
        } else {
            notePairedElsewhere()
        }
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

    /// Reclaim republishes all phone projections because another Mac may have overwritten them while this Mac was silent.
    private func notePairingHeld() {
        let wasSpeaking = speaksToPhone
        let wasElsewhere = phonePairedElsewhere
        phonePairingSettled = true
        phonePairedElsewhere = false
        deliverOwedPairingConfirmations()
        deleteRecordsFromOtherKeys()
        guard !wasSpeaking else { return }
        lastPublishedProviderCatalogStatus = nil
        lastPublishedMobileSnapshotStatus.removeAll()
        if wasElsewhere {
            doctorTransportHealth = .unmeasured
        }
        Task {
            _ = await self.publishProviderCatalogStatus()
            await self.sync.engine.republishPhonePages()
            if wasElsewhere { _ = await self.drainDeviceTransport(trigger: .coalesced) }
        }
    }

    private static var otherKeyDeletionRunning = false
    private static let otherKeyDeletionDoneKey = "NativeAgent.pairing.otherKeyRecordsDeletedFor"

    /// Once for each key this Mac holds: the transport records in iCloud signed with any other key (earlier keys, earlier installs) are
    /// deleted, so a phone never reads them again. The key's digest is kept only after the pass completes, so a failed pass runs again.
    func deleteRecordsFromOtherKeys() {
        guard let transport = deviceTransport, !Self.otherKeyDeletionRunning else { return }
        Self.otherKeyDeletionRunning = true
        Task {
            defer { Self.otherKeyDeletionRunning = false }
            let secret: Data
            do { secret = try await sync.storage.perform { try PairingSecret.requireExistingSecret() } }
            catch { return }
            let digest = SHA256.hash(data: secret).map { String(format: "%02x", $0) }.joined()
            guard UserDefaults.standard.string(forKey: Self.otherKeyDeletionDoneKey) != digest else { return }
            do {
                let storage = sync.storage
                let deleted = try await transport.deleteRecordsSignedWithOtherKeys(current: secret, stillCurrent: {
                    (try? await storage.perform { try PairingSecret.requireExistingSecret() }) == secret
                })
                // A pass a rotation stopped leaves its digest unrecorded, so the new key's own pass runs.
                guard (try? await storage.perform { try PairingSecret.requireExistingSecret() }) == secret else { return }
                UserDefaults.standard.set(digest, forKey: Self.otherKeyDeletionDoneKey)
                nativeLog("[PairingBootstrap] Deleted %d iCloud transport record(s) signed with other pairing keys", deleted)
                if deleted > 0 { syncStatus = "Deleted \(deleted) iCloud message record(s) left from earlier pairing keys." }
            } catch {
                nativeLog("[PairingBootstrap] Records from other pairing keys were not deleted; the next pairing check tries again: %@",
                          error.localizedDescription)
            }
        }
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

    /// Each acceptance this Mac owes a phone goes out again: when this Mac starts speaking to the phone, when the user pairs one, and whenever a
    /// phone is heard from. The paired-phone store holds what is owed; only the phone's acknowledgement clears it. The phone takes a repeat as a no-op.
    func deliverOwedPairingConfirmations() {
        // The published rows gate the fresh read; their own publication brings this back when they load or change.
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

    /// A phone message this Mac cannot verify still gets an answer the phone can act on: the unsigned pairing wake-up, after which the phone
    /// re-reads the pairing key from iCloud and sends again. It carries no command and nothing the phone could mistake for one.
    /// The phone's word signed with a key this Mac does not hold, message or action alike: the connection is broken until the phone pairs again.
    /// A message older than accepted contact is not the phone's latest word.
    func notePhoneRejected(at timestamp: Date) {
        let rejectedAt = min(timestamp, Date())
        if rejectedAt > (lastPhoneRejectedAt ?? .distantPast) { lastPhoneRejectedAt = rejectedAt }
    }

    func answerUnverifiablePhoneMessage(_ rejectedID: String) async {
        guard let deviceTransport, !phonePairedElsewhere, let sourceKey = try? NativeAgentICloudBridgeConstants.mobileSourceKey else { return }
        let hint = BridgeMessage.make(sender: "mac", text: "signature_invalid_resync", correlationID: rejectedID, metadata: [
            "kind": "signature_invalid_resync", "rejectedMessageId": rejectedID, "publishedAt": "",
            "pairing_secret_version": String(PairingSecret.currentSecretVersion()), "targetSourceKey": sourceKey,
        ])
        do { try await deviceTransport.send(hint) }
        catch { nativeLog("[PairingBootstrap] Pairing wake-up for %@ not sent: %@", rejectedID, error.localizedDescription) }
    }


    func notePhoneContact(at peerTimestamp: Date) {
        let contact = min(peerTimestamp, Date())
        phoneContactRead.write {
            phoneContactReadFailure = nil
            if contact > (lastPhoneContactAt ?? .distantPast) { lastPhoneContactAt = contact }
        }
        deliverOwedPairingConfirmations()
    }

    /// Contact is the saved signed evidence; the shared key carries no device identity, so it says that a phone spoke, never which one.
    /// Unreadable evidence is unknown, never silence.
    func standing(of rows: [PairedPhoneStore.Phone]) -> NAPhoneStanding {
        let live = rows.filter { $0.status != .removed }
        let connected: Bool? = phoneContactReadFailure != nil ? nil : lastPhoneContactAt != nil ? true : nil
        return NAPhoneStanding(connected: connected, waiting: live.filter { $0.status == .pending }.count,
                               approvers: live.filter { $0.status == .paired && !$0.confirmationOwed }.count,
                               confirming: live.filter(\.confirmationOwed).count)
    }

    public func checkedPhoneStanding() async -> NAPhoneStanding? {
        guard let rows = await sync.pairedPhones.checkedPhones() else { return nil }
        return standing(of: rows)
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
        guard !phoneIsOpen else { return nil }
        return "There is no recent verified contact from your iPhone. \(fact.line) Open NativeAgent on the iPhone."
    }

    private var phonePairingFact: NAPhoneConnection.Fact {
        if pairingKeyUnreadable {
            return .init(.broken, "This Mac's pairing key can't be read.", owner: .personOnMac,
                         lever: "Open Connectors → iPhone → Regenerate the pairing key, confirm Regenerate, then pair the iPhone again.")
        }
        if deviceTransport != nil, pairingPublicationOwed {
            return .init(.waiting, "This Mac's new pairing key is waiting for iCloud to take it.", owner: .network,
                         lever: "Keep this Mac online with NativeAgent open; it publishes the key on its own.")
        }
        if phonePairedElsewhere {
            return .init(.waiting, "Your iPhone is paired with another Mac (or an earlier install) on this Apple Account.",
                         owner: .personOnMac,
                         lever: "Choose Connectors → iPhone → Use my iPhone with this Mac to disconnect it from the other Mac and connect it here.")
        }
        if phoneStanding.waiting > 0 {
            return .init(.waiting, phoneStanding.line, owner: .personOnMac,
                         lever: "Open Connectors → iPhone, match the code the iPhone shows, then choose Pair.")
        }
        if phoneStanding.confirming > 0 {
            return .init(.waiting, pairingConfirmationNote.map { phoneStanding.line + " " + $0 } ?? phoneStanding.line, owner: .personOnPhone,
                         lever: "Open NativeAgent on your iPhone; it confirms on its own as soon as it hears from this Mac.")
        }
        guard phoneStanding.canApprove else {
            return .init(.waiting, phoneStanding.line, owner: .personOnPhone,
                         lever: "Open NativeAgent on your iPhone, signed in to this Apple Account, and tap Connect.")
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
        if cloudKitPushUnavailable {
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
        if let rejected = lastPhoneRejectedAt, rejected > (lastPhoneContactAt ?? .distantPast) {
            return .init(.broken,
                         """
                             Turned away the iPhone's last message (\(rejected.formatted(date: .abbreviated, time: .shortened))): it was signed with a key \
                             this Mac does not hold.
                             """,
                         owner: .personOnPhone,
                         lever: "On the iPhone, open Settings › Connection and choose Pair with Mac.")
        }
        guard let contact = lastPhoneContactAt else {
            return .init(.waiting, "No message from your iPhone yet.", owner: .personOnPhone,
                         lever: "Send a message from NativeAgent on your iPhone.")
        }
        return .init(.holds, "Last message from your iPhone: \(contact.formatted(date: .abbreviated, time: .shortened)).")
    }

}
