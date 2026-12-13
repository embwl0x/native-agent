import Foundation
import NativeAgentCore
import SenseCore
import NativeAgentShared
// Blueprint: | `MacChatTurnPresentationPort+Retry.swift` | Retry a native chat turn with its retained evidence; its Stop is registered before its lifecycle is published |

public struct MacChatRetryAdmission: Sendable {
    public let identity: MacChatTurnIdentity
    public let generation: Int
    public let turn: Turn
}

public extension MacChatTurnPresentationPort {
    func admitMacChatRetry(
        sessionId: String,
        turn: Turn,
        matchesCanonical: @MainActor () async -> Bool,
        stillMatchesLocal: @MainActor () -> Bool
    ) async -> MacChatRetryAdmission? {
        guard let generation = macChatTurns.reserveTurn(sessionId: sessionId) else {
            presentMacChatTurn(.status("Chat is already running in that session"))
            return nil
        }
        var admitted = false
        defer {
            if !admitted { _ = macChatTurns.finishRuntime(sessionId: sessionId, generation: generation) }
        }
        await awaitPendingCancelFlagWrite(for: sessionId)
        let repairAvailable = await repairChatTurnLifecyclesIfNeeded(
            knownSessionIds: knownChatSessionIDs
        ) { identity in
            await self.readCanonicalChatTurnTerminalProof(identity: identity)
        }
        guard repairAvailable,
              knownChatSessionIDs.contains(sessionId) else {
            presentMacChatTurn(.status(repairAvailable
                ? "Regenerate failed: that chat session is no longer available"
                : "Regenerate failed: lifecycle recovery is unavailable"))
            return nil
        }
        guard macChatTurns.taskGenerations[sessionId] == generation else {
            presentMacChatTurn(.status("Chat is already running in that session"))
            return nil
        }
        let held: Turn
        do { held = try TurnAdmission.registerStop(turn, sessionID: sessionId) }
        catch {
            presentMacChatTurn(.status(error.localizedDescription))
            return nil
        }
        let lifecycleIdentity = MacChatTurnIdentity(sessionId: sessionId, turnId: turn.id)
        let lifecycle = await beginChatTurnLifecycle(
            identity: lifecycleIdentity,
            generation: generation,
            at: Date()
        )
        let canonicalMatches = await matchesCanonical()
        let admissionStillCurrent = chatTurnAdmissionIsCurrent(identity: lifecycleIdentity, generation: generation)
            && canonicalMatches
            && stillMatchesLocal()
            && knownChatSessionIDs.contains(sessionId)
        guard lifecycle.persisted, lifecycle.isCurrent, admissionStillCurrent else {
            TurnAdmission.releaseStop(held)
            await abandonChatTurnLifecycleBeforeAdmission(identity: lifecycleIdentity, generation: generation)
            presentMacChatTurn(.status(lifecycle.persisted
                ? "Regenerate failed: the conversation changed before retry began"
                : "Regenerate failed: the turn could not be durably admitted"))
            return nil
        }
        admitted = true
        return MacChatRetryAdmission(identity: lifecycleIdentity, generation: generation, turn: held)
    }

    func runAdmittedMacChatRetry(
        _ admission: MacChatRetryAdmission,
        operation: @escaping @MainActor (Turn) async -> Bool,
        didComplete: @MainActor () -> Void
    ) async {
        let sessionId = admission.identity.sessionId
        let lifecycleIdentity = admission.identity
        let held = admission.turn
        defer { TurnAdmission.releaseStop(held) }
        guard macChatTurns.taskGenerations[sessionId] == admission.generation else { return }
        var regeneratedTurnCompleted = false
        let task = Task { @MainActor in
            _ = applyChatTurnLifecycleInput(MacChatTurnLifecycleInput(
                identity: lifecycleIdentity,
                kind: .retrying(action: "Retrying response"),
                occurredAt: Date()
            ))
            do {
                regeneratedTurnCompleted = try await TurnAdmission.shared.runAlone(
                    dataRoot: held.dataRoot, sessionID: sessionId, turn: held) { turn in
                    await operation(turn)
                }
            } catch {
                presentMacChatTurn(.status(error.localizedDescription))
            }
        }
        macChatTurns.tasks[sessionId] = task
        macChatTurns.streamingSessions.insert(sessionId)
        await task.value
        await finishRetryAdmission(admission)
        if regeneratedTurnCompleted { didComplete() }
    }

    private func finishRetryAdmission(_ admission: MacChatRetryAdmission) async {
        let sessionId = admission.identity.sessionId
        if let closed = closeChatTurnLifecycleIntake(sessionId: sessionId, turnId: admission.identity.turnId, at: Date()) {
            await persistChatTurnLifecycleUpdate(identity: closed.identity)
        }
        _ = macChatTurns.finishRuntime(sessionId: sessionId, generation: admission.generation)
    }

}
