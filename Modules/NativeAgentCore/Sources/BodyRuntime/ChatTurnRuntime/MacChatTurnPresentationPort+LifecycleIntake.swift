import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MacChatTurnPresentationPort+LifecycleIntake.swift` | Accept and apply native presentation evidence |

public extension MacChatTurnPresentationPort {
    /// Only admission creates lifecycle authority; later events must match its exact session and turn identity.
    @discardableResult
    func beginChatTurnLifecycle(
        identity: MacChatTurnIdentity,
        generation: Int,
        at instant: Date
    ) async -> (persisted: Bool, isCurrent: Bool) {
        let sessionId = identity.sessionId
        guard !sessionId.isEmpty, !identity.turnId.isEmpty else { return (false, false) }
        // A send Stop revoked while it was saving no longer owns the session: it must not replace its successor's lifecycle.
        guard macChatTurns.taskGenerations[sessionId] == generation else { return (false, false) }
        macChatTurns.activeTurnIDsBySession[sessionId] = identity.turnId
        // A new turn must not inherit the previous turn's screen evidence or its attention.
        macChatTurns.screenPreviewBySession.removeValue(forKey: sessionId)
        macChatTurns.nowOnBySession.removeValue(forKey: sessionId)
        let state = MacChatTurnLifecycleState(
            identity: identity,
            startedAt: instant
        )
        macChatTurns.lifecycleBySession[sessionId] = state
        do {
            try await macChatTurns.lifecycleStore.begin(state)
            return (true, chatTurnAdmissionIsCurrent(identity: identity, generation: generation))
        } catch {
            logChatTurnLifecyclePersistenceFailure("begin", error: error)
            return (false, false)
        }
    }

    func chatTurnAdmissionIsCurrent(identity: MacChatTurnIdentity, generation: Int) -> Bool {
        let state = macChatTurns.lifecycle(for: identity.sessionId)
        return state?.identity == identity && state?.cancellationRequestedAt == nil
            && macChatTurns.taskGenerations[identity.sessionId] == generation && !Task.isCancelled
    }

    /// The one reducer entry for live, terminal, and cancellation evidence.
    /// Exact identity is checked before observable state changes.
    @discardableResult
    func applyChatTurnLifecycleInput(
        _ input: MacChatTurnLifecycleInput
    ) -> MacChatTurnLifecycleState? {
        let sessionId = input.identity.sessionId
        guard macChatTurns.activeTurnIDsBySession[sessionId] == input.identity.turnId,
              let state = macChatTurns.lifecycleBySession[sessionId],
              state.identity == input.identity else {
            return nil
        }
        let reduced = MacChatTurnLifecycleReducer.reduce(state, input: input)
        if reduced != state {
            macChatTurns.lifecycleBySession[sessionId] = reduced
            if reduced.replyTextSettled != state.replyTextSettled {
                if !reduced.replyTextSettled { macChatTurns.replyingSessions.remove(sessionId) }
            }
            if reduced.presentation.lastMovementAt != state.presentation.lastMovementAt
                || reduced.presentation.writing != state.presentation.writing
                || reduced.presentation.phase != state.presentation.phase
                || reduced.replyTextSettled != state.replyTextSettled {
                macChatTurns.activityDidChange?()
            }
        }
        return reduced
    }

    @discardableResult
    func requestChatTurnCancellation(
        sessionId: String,
        turnId: String,
        at instant: Date
    ) -> MacChatTurnLifecycleState? {
        applyChatTurnLifecycleInput(MacChatTurnLifecycleInput(
            identity: MacChatTurnIdentity(sessionId: sessionId, turnId: turnId),
            kind: .cancellationRequested,
            occurredAt: instant
        ))
    }

    /// Each stream event reaches the face feed; the display coalesces its own frames.
    @discardableResult
    func recordChatTurnStreamProgress(
        identity: MacChatTurnIdentity,
        accumulatedUTF16Length: Int,
        at instant: Date
    ) -> MacChatTurnLifecycleState? {
        return applyChatTurnLifecycleInput(MacChatTurnLifecycleInput(
            identity: identity,
            kind: .streamProgress(accumulatedUTF16Length: accumulatedUTF16Length),
            occurredAt: instant
        ))
    }

    /// Closes process-local intake. A stream/task that exits without already
    /// carrying terminal proof becomes outcome-unknown; closure alone is never
    /// relabeled completed, failed, or canceled.
    @discardableResult
    func closeChatTurnLifecycleIntake(
        sessionId: String,
        turnId: String,
        at instant: Date
    ) -> MacChatTurnLifecycleState? {
        guard macChatTurns.activeTurnIDsBySession[sessionId] == turnId,
              var state = macChatTurns.lifecycleBySession[sessionId],
              state.identity.turnId == turnId else { return nil }
        if !state.presentation.isTerminal {
            state = MacChatTurnLifecycleReducer.reduce(
                state,
                input: MacChatTurnLifecycleInput(
                    identity: state.identity,
                    kind: .outcomeUnknown(
                        reason: "I'm not sure that finished \u{2014} if my answer isn't here, say it again and I'll pick it up."
                    ),
                    occurredAt: instant
                )
            )
            macChatTurns.lifecycleBySession[sessionId] = state
        }
        macChatTurns.activeTurnIDsBySession.removeValue(forKey: sessionId)
        // Release desktop frames when work ends so a transient preview does not retain the user's screen; the turn's attention ends with it.
        macChatTurns.screenPreviewBySession.removeValue(forKey: sessionId)
        macChatTurns.nowOnBySession.removeValue(forKey: sessionId)
        return state
    }

    func discardChatTurnLifecycleIntake(sessionId: String, turnId: String) {
        guard macChatTurns.activeTurnIDsBySession[sessionId] == turnId else { return }
        macChatTurns.activeTurnIDsBySession.removeValue(forKey: sessionId)
        if macChatTurns.lifecycleBySession[sessionId]?.identity.turnId == turnId {
            macChatTurns.lifecycleBySession.removeValue(forKey: sessionId)
        }
        macChatTurns.screenPreviewBySession.removeValue(forKey: sessionId)
        macChatTurns.nowOnBySession.removeValue(forKey: sessionId)
    }

    @discardableResult
    func persistChatTurnLifecycleUpdate(identity: MacChatTurnIdentity) async -> Bool {
        guard let state = macChatTurns.lifecycleBySession[identity.sessionId],
              state.identity == identity else { return false }
        do {
            let retained = try await macChatTurns.lifecycleStore.update(state)
            if !retained {
                // Retain the current projection but require canonical repair on the next admission when durable ownership is missing.
                macChatTurns.chatTurnLifecycleRepairCompleted = false
                logChatTurnLifecyclePersistenceFailure(
                    "update",
                    error: MacChatTurnLifecycleStoreError.missingExactTurn
                )
            }
            return retained
        } catch {
            macChatTurns.chatTurnLifecycleRepairCompleted = false
            logChatTurnLifecyclePersistenceFailure("update", error: error)
            return false
        }
    }

    @discardableResult
    func settleChatTurnLifecycle(
        identity: MacChatTurnIdentity,
        kind: MacChatTurnLifecycleInput.Kind,
        at instant: Date = Date()
    ) async -> MacChatTurnLifecycleState? {
        guard let state = applyChatTurnLifecycleInput(MacChatTurnLifecycleInput(
            identity: identity,
            kind: kind,
            occurredAt: instant
        )) else { return nil }
        _ = await persistChatTurnLifecycleUpdate(identity: state.identity)
        return state
    }

    func abandonChatTurnLifecycleBeforeAdmission(identity: MacChatTurnIdentity, generation: Int) async {
        _ = macChatTurns.finishRuntime(sessionId: identity.sessionId, generation: generation)
        discardChatTurnLifecycleIntake(
            sessionId: identity.sessionId,
            turnId: identity.turnId
        )
        do {
            try await macChatTurns.lifecycleStore.remove(
                sessionId: identity.sessionId,
                turnId: identity.turnId
            )
        } catch {
            logChatTurnLifecyclePersistenceFailure("admission_rollback", error: error)
        }
    }

    func readCanonicalChatTurnTerminalProof(
        identity: MacChatTurnIdentity
    ) async -> MacChatTurnTranscriptTerminalProof {
        do {
            return try await macChatTurns.chatTurnTranscriptProofReader.proof(for: identity)
        } catch {
            logChatTurnLifecyclePersistenceFailure("transcript_proof", error: error)
            return .unavailable
        }
    }

    @discardableResult
    func repairChatTurnLifecyclesIfNeeded(
        knownSessionIds: Set<String>,
        at instant: Date = Date(),
        loadProof: @MainActor (MacChatTurnIdentity) async -> MacChatTurnTranscriptTerminalProof
    ) async -> Bool {
        guard !macChatTurns.chatTurnLifecycleRepairCompleted else { return true }
        let records: [MacChatPersistedTurnLifecycle]
        do {
            records = try await macChatTurns.lifecycleStore.records()
        } catch {
            logChatTurnLifecyclePersistenceFailure("repair_load", error: error)
            return false
        }
        var hasPendingRepairWork = false
        var repairPersistenceFailed = false

        for record in records {
            let hasCheckpoint: Bool
            do {
                hasCheckpoint = try await macChatTurns.lifecycleStore.hasCheckpoint(
                    dataRoot: macChatTurns.dataRoot, identity: record.identity)
            } catch {
                hasPendingRepairWork = true
                logChatTurnLifecyclePersistenceFailure("repair_checkpoint", error: error)
                continue
            }
            if hasCheckpoint && !record.isTerminal { hasPendingRepairWork = true }
            let isIndexed = knownSessionIds.contains(record.sessionId)
            // Active indexed turns settle themselves; unindexed ownership
            // keeps repair pending until its outcome can be inspected.
            guard macChatTurns.activeTurnIDsBySession[record.sessionId] == nil else {
                if !isIndexed { hasPendingRepairWork = true }
                continue
            }
            if !isIndexed && record.isTerminal { continue }
            // An outcome-unknown record may hold a waiting ending (the file stores it in that pair); its saved reply says which.
            let proof = record.isTerminal && record.phase != .outcomeUnknown ? .absent : await loadProof(record.identity)
            guard macChatTurns.activeTurnIDsBySession[record.sessionId] == nil else {
                if !isIndexed { hasPendingRepairWork = true }
                continue
            }
            guard let repaired = MacChatTurnLifecycleRestartRepair.repair(
                record: record,
                transcriptProof: proof,
                hasCheckpoint: hasCheckpoint,
                at: instant
            ) else {
                if !isIndexed { hasPendingRepairWork = true }
                continue
            }
            // Only indexed sessions publish; their exact live terminal truth
            // is immutable even when durable evidence lags behind it.
            let liveState = macChatTurns.lifecycleBySession[record.sessionId]
            let liveTerminalWins = isIndexed && liveState?.identity == record.identity
                && liveState?.presentation.isTerminal == true
            let settled = liveTerminalWins ? (liveState ?? repaired) : repaired
            if isIndexed && !liveTerminalWins {
                macChatTurns.lifecycleBySession[record.sessionId] = settled
            }
            if !record.isTerminal {
                do {
                    if try await macChatTurns.lifecycleStore.update(settled) == false {
                        repairPersistenceFailed = true
                    }
                } catch {
                    repairPersistenceFailed = true
                    logChatTurnLifecyclePersistenceFailure(isIndexed ? "repair_update" : "repair_unindexed", error: error)
                }
            }
        }
        macChatTurns.chatTurnLifecycleRepairCompleted = !hasPendingRepairWork && !repairPersistenceFailed
        return !repairPersistenceFailed
    }

    private func logChatTurnLifecyclePersistenceFailure(_ operation: String, error: Error) {
        let safe = NativeAppSecretRedactor.redactText(String(describing: error))
        nativeLog("Mac chat turn lifecycle %@ failed: %@", operation, safe)
    }

}

