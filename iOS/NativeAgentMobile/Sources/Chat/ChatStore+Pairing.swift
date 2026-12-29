import Foundation
import NativeAgentShared
// Blueprint: | `ChatStore+Pairing.swift` | A confirmed change of Mac: what was written for the earlier pairing stays with it, stopped and copyable, every wait on it ends, and the chat starts clean for the new one |

extension ChatStore {
    private static let knownPairingKey = "NativeAgentMobile.chatPairing.v1"

    var currentPairing: String? {
        let sync = iCloudSyncEngine.shared
        if sync.pairingStore?.repairPaused == true { return defaults.string(forKey: Self.knownPairingKey) }
        return sync.pairingFingerprint
    }

    func pauseForRepair(pairing: String?) {
        if let pairing { defaults.set(pairing, forKey: Self.knownPairingKey) }
    }

    func resumeAfterRepair(_ pairing: String) {
        if defaults.string(forKey: Self.knownPairingKey) == pairing {
            waitingForRepairRead = pairing
            Task {
                await restored()
                guard currentPairing == pairing, waitingForRepairRead == pairing else { return }
                guard outgoing.contains(where: { $0.pairingFingerprint == pairing && $0.mayBeInCloud }) else {
                    waitingForRepairRead = nil
                    pairingDidChange()
                    return
                }
                do {
                    try await PhoneHand.shared.read()
                    outgoingCauseEnded(.contact)
                } catch { errorBanner = "I’m waiting to check your messages. " + error.localizedDescription }
            }
        }
        pairingDidChange()
        if sharedInboxRequested { importSharedItems() }
    }

    func pairingDidChange() {
        if let material = iCloudSyncEngine.shared.pairingStore?.material, material != .unavailable {
            PhoneHand.shared.open(for: material.secret)
        }
        guard iCloudSyncEngine.shared.pairingStore?.repairPaused != true else { return }
        if let restorationTask {
            Task {
                await restorationTask.value
                pairingDidChange()
            }
            return
        }
        guard let material = iCloudSyncEngine.shared.pairingStore?.material, material != .unavailable else { return }
        let known = defaults.string(forKey: Self.knownPairingKey)
        let current = AgentNameCache.fingerprint(material.secret)
        guard let current else { return }
        if let known, known != current { leavePairing(known) }
        if known != current { defaults.set(current, forKey: Self.knownPairingKey) }
        bindDrafts(to: current)
        outgoingCauseEnded(.pairing)
        scheduleQueuedSendDrain()
    }

    private func leavePairing(_ pairing: String) {
        waitingForRepairRead = nil
        requestingStop.removeAll()
        onPairingLeft?()
        voiceLine?.leavePlace()
        cancelSessionSwitch()
        outgoing = outgoing.compactMap { send in
            guard send.pairingFingerprint == pairing || send.pairingFingerprint.isEmpty else { return send }
            var row = send
            guard row.reached != .taken, row.pull != .away else { return nil }
            row.withdrawal = nil
            row.preparing = false
            row.reached = .waiting
            row.pull = nil
            row.stop(OutgoingStop(cause: .user))
            return row
        }
        leaveDrafts(with: pairing)
        ownRuns = [:]
        sendProgress = [:]
        cloudRest?.wake.cancel()
        cloudRest = nil
        errorBanner = nil
        forgetLocallyCreatedSession()
        forgetFirstSession()
        MobileChatSelectionIntent.followMain()
        setSelectedSessionID(nil)
        draftReloads += 1
    }
}
