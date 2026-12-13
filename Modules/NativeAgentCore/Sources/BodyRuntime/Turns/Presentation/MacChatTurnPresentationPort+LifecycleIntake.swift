import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MacChatTurnPresentationPort+LifecycleIntake.swift` | Accept and apply native presentation evidence |

public extension MacChatTurnPresentationPort {
    @discardableResult
    func beginChatTurnLifecycle(
        identity: MacChatTurnIdentity,
        generation: Int,
        at instant: Date
    ) async -> (persisted: Bool, isCurrent: Bool) {
        let sessionId = identity.sessionId
        guard !sessionId.isEmpty, !identity.turnId.isEmpty else { return (false, false) }
        guard macChatTurns.taskGenerations[sessionId] == generation else { return (false, false) }
        macChatTurns.activeTurnIDsBySession[sessionId] = identity.turnId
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
        let lifecycleAtStart = macChatTurns.lifecycleBySession
        let publicationReads = Dictionary(uniqueKeysWithValues: knownSessionIds.map { ($0, LatestRead()) })
        let publicationTickets = publicationReads.mapValues { $0.begin() }
        let repairId = UUID()
        macChatTurns.lifecycleRepairReads[repairId] = publicationReads
        defer { macChatTurns.lifecycleRepairReads[repairId] = nil }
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
            let sessionId = record.sessionId
            let isIndexed = knownSessionIds.contains(sessionId)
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
            guard macChatTurns.activeTurnIDsBySession[sessionId] != record.turnId else {
                if !isIndexed { hasPendingRepairWork = true }
                continue
            }
            if !isIndexed && record.isTerminal { continue }
            let proof = record.isTerminal && record.phase != .outcomeUnknown ? .absent : await loadProof(record.identity)
            guard macChatTurns.activeTurnIDsBySession[sessionId] != record.turnId else {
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
            let live = macChatTurns.lifecycleBySession[sessionId]
            let liveTerminal = live?.identity == record.identity && live?.presentation.isTerminal == true ? live : nil
            let settled = liveTerminal ?? repaired
            if !record.isTerminal {
                do {
                    guard try await macChatTurns.lifecycleStore.update(settled) else { continue }
                } catch {
                    repairPersistenceFailed = true
                    logChatTurnLifecyclePersistenceFailure(isIndexed ? "repair_update" : "repair_unindexed", error: error)
                }
            }
            let prior = lifecycleAtStart[sessionId]
            if let read = publicationReads[sessionId], let ticket = publicationTickets[sessionId],
               liveTerminal == nil, prior == nil || prior?.identity == record.identity,
               macChatTurns.activeTurnIDsBySession[sessionId] == nil {
                read.publish(ticket) { macChatTurns.lifecycleBySession[sessionId] = settled }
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

