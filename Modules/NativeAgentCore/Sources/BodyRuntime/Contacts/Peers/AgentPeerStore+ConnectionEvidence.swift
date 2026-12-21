import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import ProviderRouting
// Blueprint: | `AgentPeerStore+ConnectionEvidence.swift` | Connection challenge, round-trip proof, availability and evidence repair writes. |

extension AgentPeerStore {
    func refreshProgram(_ contact: AgentPeerContact, replacing previous: AgentACPExecutable,
                      with updated: AgentACPExecutable) throws -> AgentACPExecutable {
        try CredentialFileLock.withLock(fileURL) {
            var peers = try read()
            guard let index = peers.firstIndex(where: { $0.id == contact.id && $0.endpoint == contact.endpoint && $0.transport == .mcpHost }),
                  peers[index].ability == contact.ability, peers[index].allowElevation == contact.allowElevation,
                  peers[index].credentialKey == contact.credentialKey, peers[index].unavailableAt == contact.unavailableAt else {
                throw JobRefusal("The \(contact.name) contact changed. Read agent.contacts before retrying.")
            }
            if let bound = peers[index].approvedACPExecutable, bound == updated { return bound }
            guard peers[index].approvedACPExecutable == previous else { throw JobRefusal("\(contact.name) changed during launch. Check agent.contacts.") }
            peers[index].approvedExecutablePath = updated.path
            peers[index].acpExecutable = updated
            try write(peers)
            return updated
        }
    }

    @discardableResult public func approveExecutable(peerID: String, path: String, version: String? = nil) throws -> Bool {
        try prepareDirectory()
        return try CredentialFileLock.withLock(fileURL) {
            var peers = try read()
            guard let index = peers.firstIndex(where: { $0.id == peerID && [.mcpHost, .acp].contains($0.transport) }) else { return false }
            var receipt = try AgentACPExecutable.capture(path: path)
            receipt.version = version
            peers[index].approvedExecutablePath = peers[index].transport == .acp ? receipt.path : path
            peers[index].acpExecutable = receipt
            try write(peers)
            return true
        }
    }

    public func recordProof(peerID: String, inbound: Bool = false, outbound: Bool = false,
                            message: String? = nil) {
        guard inbound || outbound, Self.validID(peerID) else { return }
        let contactAt = Date()
        let stamp = NativeTimestampFormat.fractionalZulu(contactAt)
        retainEvidence(peerID: peerID, operation: "proof") {
            var peers = try read()
            guard let index = peers.firstIndex(where: { $0.id == peerID }) else { return false }
            if inbound {
                peers[index].provenInboundAt = stamp
                if peers[index].transport != .acp && peers[index].transport != .desktop,
                   peers[index].credentialKey == AgentPeerContact.credentialKey(for: peerID),
                   let unavailable = peers[index].unavailableAt {
                    if let marked = NativeTimestampFormat.parseISO8601FractionalFirst(unavailable), marked < contactAt {
                        peers[index].unavailableAt = nil
                    }
                }
            }
            if inbound, var probe = peers[index].connectionProbe,
               probe.receivedAt == nil, probe.expiresAt > Date(),
               probe.endpoint == peers[index].endpoint, probe.credentialKey == peers[index].credentialKey,
               message?.trimmingCharacters(in: .whitespacesAndNewlines) == probe.nonce {
                probe.receivedAt = stamp
                peers[index].connectionProbe = probe
            }
            if outbound { peers[index].provenOutboundAt = stamp }
            try write(peers)
            return true
        }
    }

    package func beginConnectionProbe(peerID: String, timeout: TimeInterval) throws -> String {
        try prepareDirectory()
        return try CredentialFileLock.withLock(fileURL) {
            var peers = try read()
            guard let index = peers.firstIndex(where: { $0.id == peerID && $0.transport == .mcpHost }) else {
                throw AgentPeerStoreError.invalidContact.failure(file: fileURL)
            }
            let nonce = AgentHostDirectory.probeToken + ":" + UUID().uuidString.lowercased()
            peers[index].connectionProbe = AgentConnectionProbe(nonce: nonce, endpoint: peers[index].endpoint,
                credentialKey: peers[index].credentialKey, expiresAt: Date().addingTimeInterval(timeout))
            try write(peers)
            return nonce
        }
    }

    package func finishConnectionProbe(peerID: String, nonce: String, ran: Bool, workspace: String,
                                       recipe: AgentRecipeStore.Recipe? = nil) throws -> Bool {
        try CredentialFileLock.withLock(fileURL) {
            var peers = try read()
            guard let index = peers.firstIndex(where: { $0.id == peerID }),
                  let probe = peers[index].connectionProbe, probe.nonce == nonce else { return false }
            peers[index].connectionProbe = nil
            let peer = peers[index]
            let arrived = ran && probe.receivedAt != nil && probe.endpoint == peer.endpoint
                && probe.credentialKey == peer.credentialKey
            if arrived, let at = probe.receivedAt {
                peers[index].mcpReturnProof = AgentRoundTripProof(at: at, endpoint: peer.endpoint,
                    executable: nil, version: nil, workspace: workspace, credentialKey: peer.credentialKey)
                try peer.stampVersions(&peers[index].mcpReturnProof!, recipe: recipe)
                peers[index].unavailableAt = nil
            }
            try write(peers)
            return arrived
        }
    }

    public func recordRoundTrip(peerID: String, executable: String? = nil,
                                version: String? = nil, workspace: String, recipe: AgentRecipeStore.Recipe? = nil) {
        retainEvidence(peerID: peerID, operation: "round-trip") {
            var peers = try read()
            guard let index = peers.firstIndex(where: { $0.id == peerID }) else { return false }
            let peer = peers[index]
            var proof = AgentRoundTripProof(
                at: NativeTimestampFormat.fractionalZulu(Date()), endpoint: peer.endpoint,
                executable: executable, version: version, workspace: workspace, credentialKey: peer.credentialKey)
            try peer.stampVersions(&proof, recipe: recipe)
            peers[index].roundTripProof = proof
            peers[index].unavailableAt = nil
            try write(peers)
            return true
        }
    }

    public func clearUnavailable(peerID: String, before: Date, keepingStep: Bool = false) {
        retainEvidence(peerID: peerID, operation: "answered") {
            var peers = try read()
            guard let index = peers.firstIndex(where: { $0.id == peerID }), let stamp = peers[index].unavailableAt,
                  !(keepingStep && peers[index].unavailableStep != nil),
                  let marked = NativeTimestampFormat.parseISO8601FractionalFirst(stamp), marked < before else { return false }
            peers[index].unavailableAt = nil
            try write(peers)
            return true
        }
    }

    public func clearUnavailable(peerID: String, since: Date) {
        retainEvidence(peerID: peerID, operation: "clear-unavailable") {
            var peers = try read()
            guard let index = peers.firstIndex(where: { $0.id == peerID }),
                  let stamp = peers[index].unavailableAt else { return false }
            let fractional = stamp.contains(".")
            guard let marked = NativeTimestampFormat.parseISO8601FractionalFirst(stamp), marked >= since,
                  fractional || marked > since else { return false }
            peers[index].unavailableAt = nil
            try write(peers)
            return true
        }
    }

    public func recordUnavailable(peerID: String, step: String? = nil) {
        retainEvidence(peerID: peerID, operation: "unavailable") {
            var peers = try read()
            guard let index = peers.firstIndex(where: { $0.id == peerID }) else { return false }
            peers[index].unavailableAt = NativeTimestampFormat.fractionalZulu(Date())
            peers[index].unavailableStep = step
            try write(peers)
            return true
        }
    }

    private func retainEvidence(peerID: String, operation: String, _ mutation: () throws -> Bool) {
        do {
            try prepareDirectory()
            if try CredentialFileLock.withLock(fileURL, mutation) {
                RepairOwed.settle(fileURL.deletingLastPathComponent().deletingLastPathComponent(),
                    operation: "agent.contact.evidence:" + peerID + ":" + operation,
                    evidence: .init(source: fileURL.path, id: peerID))
            }
        } catch { recordEvidenceFailure(peerID: peerID, operation: operation, error: error) }
    }

    public func recordEvidenceFailure(peerID: String, operation: String, error: Error) {
        RepairOwed.owe(fileURL.deletingLastPathComponent().deletingLastPathComponent(),
            id: UUID().uuidString.lowercased(), kind: .act,
            operation: "agent.contact.evidence:" + peerID + ":" + operation, owner: fileURL.path,
            words: """
                Contact \(peerID) \(operation) evidence could not be retained: \(error.localizedDescription). Its completed work must not be resent \
                to replace missing evidence.
                """,
            lever: "Repair the contact evidence store, then reconcile the original operation's receipt.")
    }

}
