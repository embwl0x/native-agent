import Foundation
import NativeAgentShared
// Blueprint: | `ChatStore+Pairing.swift` | A confirmed change of Mac: what was written for the earlier pairing stays with it, stopped and copyable, every wait on it ends, and the chat starts clean for the new one |

extension ChatStore {
    private static let knownPairingKey = "NativeAgentMobile.chatPairing.v1"

    func pairingDidChange() {
        if let material = iCloudSyncEngine.shared.pairingStore?.material, material != .unavailable {
            PhoneHand.shared.open(for: material.secret)
        }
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
        if let known, known != current { leavePairing(known) }
        guard let current else {
            defaults.removeObject(forKey: Self.knownPairingKey)
            return
        }
        if known != current { defaults.set(current, forKey: Self.knownPairingKey) }
        bindDrafts(to: current)
        outgoingCauseEnded(.pairing)
    }

    private func leavePairing(_ pairing: String) {
        onPairingLeft?()
        voiceLine?.leavePlace()
        cancelSessionSwitch()
        outgoing = outgoing.compactMap { send in
            guard send.pairingFingerprint == pairing || send.pairingFingerprint.isEmpty else { return send }
            var row = send
            guard row.reached != .taken, row.pull != .away else { return nil }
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
