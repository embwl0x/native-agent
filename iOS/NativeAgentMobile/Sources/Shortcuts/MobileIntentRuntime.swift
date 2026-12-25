import Foundation
import NativeAgentShared
// Blueprint: | `MobileIntentRuntime.swift` | Paired Shortcuts agent validation, the outcome of the one message a Shortcut sent, looked for by its own name, and approval settlement, on pages the Mac is asked for when this phone does not hold the request |

@MainActor
enum MobileIntentRuntime {
    private static var retainedPairing: PairingStore?

    static func prepare() throws {
        let bridge = iCloudBridge.shared
        if bridge.pairingStore == nil {
            retainedPairing = PairingStore()
            bridge.pairingStore = retainedPairing
        }
        guard let pairing = bridge.pairingStore, pairing.usesICloudTransport else {
            throw failure("Open NativeAgent and pair this iPhone with your Mac first.")
        }
        iCloudSyncEngine.shared.pairingStore = pairing
        ChatRuntimeControls.primeDeviceSourceKey()
        bridge.setup()
        guard bridge.usesCloudKitDeviceTransport else {
            throw failure("CloudKit is unavailable. Open NativeAgent to check the connection.")
        }
    }

    static func agent() async throws -> MobileAgentEntity {
        try prepare()
        await iCloudBridge.shared.deviceIncomingSetupTask?.value
        await iCloudSyncEngine.shared.refreshLightweightSnapshots()
        let sync = iCloudSyncEngine.shared
        guard let fingerprint = AgentNameCache.fingerprint(sync.pairingStore?.iCloudPairingSecret),
              let name = sync.agentName else {
            throw failure("Your agent's name has not synced yet. Open NativeAgent to sync with the Mac.")
        }
        return MobileAgentEntity(id: fingerprint, name: name)
    }

    static func validate(_ agent: MobileAgentEntity) async throws {
        guard try await self.agent().id == agent.id else {
            throw failure("This shortcut belongs to a different pairing. Choose your current agent.")
        }
    }

    static func reply(to text: String, sessionID: String? = nil, expectedPairing: String) async throws -> String {
        try prepare()
        await iCloudBridge.shared.deviceIncomingSetupTask?.value
        await ChatStore.shared.restored()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw failure("Enter a message to send.")
        }
        guard let session = sessionID ?? ChatStore.shared.ourConversation() else {
            throw failure("I'm still getting our conversation from your Mac. Ask me again in a moment.")
        }
        let id = UUID()
        let metadata = try PairedMacClient.chatSendMetadata(
            controls: .defaults, suppressRemoteUserAppend: false, replacementAssistantMessageID: nil)
        var unsure: (any Error)?
        do {
            _ = try await iCloudBridge.shared.sendChatMessage(
                id: id.uuidString, text: text, sessionID: session, metadata: metadata, expectedPairing: expectedPairing)
        } catch {
            guard !(error is CancellationError), OutgoingStop(error).mayHaveArrived else { throw error }
            unsure = error
        }
        while true {
            try Task.checkCancellation()
            guard AgentNameCache.fingerprint(iCloudBridge.shared.pairingStore?.iCloudPairingSecret) == expectedPairing else {
                throw failure("This iPhone's pairing changed before I answered. Look for the answer on the Mac you asked.")
            }
            if try await hasRead() {
                guard let asked = try PhoneHand.shared.became(id, in: session)?.asked else {
                    throw unsure ?? failure("Your message was taken out of the conversation before I answered it.")
                }
                unsure = nil
                if let answer = try answer(to: id.uuidString, asked, in: session) { return answer }
            }
            try await Task.sleep(for: .seconds(1))
        }
    }

    private static func hasRead() async throws -> Bool {
        do {
            try await PhoneHand.shared.read()
            return true
        } catch SyncError.busy {
            return false
        } catch {
            guard OutgoingStop(error).cause == .connection else { throw error }
            return false
        }
    }

    private static func answer(to id: String, _ asked: ConversationRoom.Asked?, in session: String) throws -> String? {
        if let run = asked?.joined, run != id {
            return try answer(to: run, UUID(uuidString: run).flatMap { try PhoneHand.shared.became($0, in: session)?.asked }, in: session)
        }
        let reply = try PhoneHand.shared.answer(to: id, in: session)
        if let ending = asked?.ending {
            let partial = reply?.text.trimmedNonEmpty
            guard ending.state != "silent" else { return partial ?? "" }
            throw failure([partial, ending.words.trimmedNonEmpty ?? "The reply may have ended early."].compactMap { $0 }.joined(separator: "\n\n"))
        }
        guard let reply else { return nil }
        guard reply.completionState == "completed" else {
            throw failure([reply.text.trimmedNonEmpty, reply.failureDetail ?? "The reply may have ended early."].compactMap { $0 }.joined(separator: "\n\n"))
        }
        return reply.text
    }

    static func pendingApprovals(requireCurrentRead: Bool) async throws -> [ApprovalRequest] {
        try prepare()
        await iCloudBridge.shared.deviceIncomingSetupTask?.value
        if requireCurrentRead { try await PhoneHand.shared.askForPages() }
        await iCloudBridge.shared.refreshFromNow()
        let sync = iCloudSyncEngine.shared
        let current = await sync.refreshApprovalsSnapshot()
        if requireCurrentRead {
            guard let current else { throw failure("The current approvals snapshot is unavailable.") }
            return current.filter { $0.outcome == .pending }
        }
        guard sync.approvalsSnapshotLoaded else { throw failure("Approvals have not synced from the Mac yet.") }
        return sync.approvals.filter { $0.outcome == .pending }
    }

    static func decide(id: String, approve: Bool, shown: String, pairing: String) async throws -> String? {
        try prepare()
        await iCloudBridge.shared.deviceIncomingSetupTask?.value
        await iCloudSyncEngine.shared.refreshApprovalsSnapshot()
        if !iCloudSyncEngine.shared.approvals.contains(where: { $0.id == id && $0.outcome == .pending }) {
            _ = try await pendingApprovals(requireCurrentRead: true)
        }
        guard let request = iCloudSyncEngine.shared.approvals.first(where: { $0.id == id }) else {
            throw failure("This request hasn't reached this iPhone yet. It opens when your Mac sends it. Decide it there.")
        }
        guard request.outcome == .pending else { throw failure("\(request.title): \(request.decisionSummary). Nothing was sent.") }
        guard request.canDecideOnPhone else {
            throw failure("This request is answered on your Mac. Nothing was sent.")
        }
        let decision = try await iCloudSyncEngine.shared.inboxDecision(id: id, approve: approve, pairing: pairing, shown: shown)
        return try await decide(decision.submission, pairing: pairing, shown: shown)
    }

    @discardableResult
    static func decide(_ submission: FaceActSubmission, pairing: String, shown: String? = nil) async throws -> String? {
        let sync = iCloudSyncEngine.shared
        guard pairing == AgentNameCache.fingerprint(sync.pairingStore?.iCloudPairingSecret) else {
            throw failure("The pairing changed, so I didn’t send your decision. Open the request on your Mac.")
        }
        let outcome = await sync.faceOutcome(page: "inbox", submission: submission, shown: shown)
        if let failure = outcome.failure { throw failure }
        if outcome.unresolved {
            throw SyncError.responseUnconfirmed(outcome.words ?? "Your Mac hasn't confirmed this decision. Look at the request before deciding again.")
        }
        await sync.refreshApprovalsSnapshot()
        return outcome.words
    }

    nonisolated static func failure(_ message: String) -> NSError {
        NSError(domain: "NativeAgentMobileIntent", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
