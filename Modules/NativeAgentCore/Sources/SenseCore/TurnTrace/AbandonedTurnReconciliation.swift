import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AbandonedTurnReconciliation.swift` | Engine-owned checkpoint recovery and cancellation-aware trace flush |

@MainActor
package final class AbandonedTurnReconciliation {
    private let dataRoot: URL
    private let traceBus: TurnTraceBus
    private var generation: UUID?
    private var sweepTask: Task<Void, Never>?
    private var resuming: Set<String> = []
    private var recoveringSessions: Set<String> = []

    package struct RecoveryChanged: NotificationCenter.AsyncMessage {
        package typealias Subject = NSObject
    }

    package func recovering(_ session: String) -> Bool {
        generation == nil || sweepTask != nil || recoveringSessions.contains(session)
    }

    private var prepare: (@Sendable (TurnCheckpoint) async throws -> Bool)?
    private var saveStoppedReply: (@Sendable (TurnCheckpoint) async throws -> Void)?
    private var resume: (@Sendable (TurnCheckpoint, Bool) async throws -> Void)?

    package nonisolated init(dataRoot: URL, traceBus: TurnTraceBus) {
        self.dataRoot = dataRoot
        self.traceBus = traceBus
    }

    private func inFlight() -> Set<String> { Set(ChatCancelFlag.inFlightTurns(dataRoot: dataRoot).map(\.turnId)) }

    package func arm(prepare: @escaping @Sendable (TurnCheckpoint) async throws -> Bool,
                     saveStoppedReply: @escaping @Sendable (TurnCheckpoint) async throws -> Void,
                     resume: @escaping @Sendable (TurnCheckpoint, Bool) async throws -> Void) {
        guard generation == nil else { return }
        self.prepare = prepare
        self.saveStoppedReply = saveStoppedReply
        self.resume = resume
        generation = UUID()
        _ = AbandonedTurnReconciler.processEpoch
        sweepAtLaunch()
    }

    package func disarm() {
        generation = nil
        sweepTask?.cancel()
        prepare = nil
        saveStoppedReply = nil
        resume = nil
    }

    package func reconcile(sessionId: String, turnId: String, userAuthorized: Bool = false) async throws {
        try Task.checkCancellation()
        guard let prepare, let saveStoppedReply, let resume else {
            throw ToolFailureError("Checkpoint recovery is not running for this data root.", effects: .none)
        }
        let recoveryID = turnId.isEmpty ? "session:" + sessionId : turnId
        guard !inFlight().contains(turnId), resuming.insert(recoveryID).inserted else {
            throw ToolFailureError("This turn is already running; its recovery has not been repeated.", effects: .none)
        }
        defer { resuming.remove(recoveryID) }
        do {
            if sessionId.isEmpty {
                let found = try TurnCheckpoint.unfinished(dataRoot: dataRoot)
                if let error = found.unread.values.first { throw error }
                for session in Set(found.turns.map(\.sessionId)).sorted() {
                    try Task.checkCancellation()
                    try await reconcile(sessionId: session, turnId: "", userAuthorized: userAuthorized)
                }
                try Task.checkCancellation()
                return
            }
            if turnId.isEmpty {
                var failed: Error?
                for turn in try TurnCheckpoint.turnIds(dataRoot: dataRoot, sessionId: sessionId) {
                    try Task.checkCancellation()
                    do { try await reconcile(sessionId: sessionId, turnId: turn, userAuthorized: userAuthorized) } catch { failed = error }
                }
                if let failed { throw failed }
                try Task.checkCancellation()
                return
            }
            var checkpoint: TurnCheckpoint?
            do { checkpoint = try TurnCheckpoint.read(dataRoot: dataRoot, sessionId: sessionId, turnId: turnId) }
            catch is TurnCheckpoint.Damaged {
                return try await AbandonedTurnReconciler(dataRoot: dataRoot).endUnreadable(turnId: turnId, sessionId: sessionId, at: Date())
            }
            let lane = TurnTracePersistLane(dataRootOverride: dataRoot)
            var evidence: (hasTerminal: Bool, hasReplyTerminal: Bool, confirmsCheckpointProse: Bool,
                           hasTrace: Bool, state: TurnTraceEvent.TerminalState?) = (false, false, false, false, nil)
            let waiting = if let checkpoint { try await prepare(checkpoint) } else { false }
            do { evidence = try await lane.terminalEvidence(forTurn: turnId, acceptedAt: waiting ? nil : checkpoint?.acceptedAt) }
            catch is TurnTracePersistLane.TraceExpired { checkpoint?.stoppedReason = "trace_expired" }
            try Task.checkCancellation()
            if var checkpoint {
                if checkpoint.pendingMessageRuns != nil {
                    guard let current = try TurnCheckpoint.read(dataRoot: dataRoot, sessionId: sessionId, turnId: turnId),
                          current.runId == checkpoint.runId, current.pendingMessageRuns == nil else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    let reason = checkpoint.stoppedReason
                    checkpoint = current
                    checkpoint.stoppedReason = reason ?? current.stoppedReason
                }
                let settlingAttention = try Attention.requiresSettlement(checkpoint, dataRoot: dataRoot)
                let retired = try await AbandonedTurnReconciler(dataRoot: dataRoot).settleCheckpoint(
                    checkpoint, evidence: evidence, saveStoppedReply: saveStoppedReply)
                if !retired {
                    try await resume(checkpoint, userAuthorized)
                    try Task.checkCancellation()
                    try await traceBus.flush(turnId: turnId)
                    try Task.checkCancellation()
                    try await confirmed(checkpoint, lane: lane, settlingAttention: settlingAttention)
                }
            } else {
                guard evidence.hasTrace else { throw UnknownTurn() }
                if !evidence.hasTerminal {
                    try await AbandonedTurnReconciler(dataRoot: dataRoot).endCutOff(
                        turnId: turnId, sessionId: sessionId, at: Date(), reason: "no_checkpoint")
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch is UnknownTurn {
            throw ToolFailureError("No checkpoint or retained trace was found for turn \(turnId). "
                + "What Home shows as wrong names its own turn in its next call; make that call as written.", effects: .none)
        } catch {
            throw ToolFailureError("Turn \(turnId) still needs recovery: \(error.localizedDescription)", effects: .unknown,
                owner: AbandonedTurnReconciler.owner(sessionId: sessionId, turnId: turnId),
                nextCall: AbandonedTurnReconciler.repairCall(sessionId: sessionId, turnId: turnId))
        }
    }

    private struct UnknownTurn: Error {}

    private func confirmed(_ checkpoint: TurnCheckpoint, lane: TurnTracePersistLane, settlingAttention: Bool) async throws {
        guard try TurnCheckpoint.read(dataRoot: dataRoot, sessionId: checkpoint.sessionId, turnId: checkpoint.turnId) == nil else {
            throw ToolFailureError("The resumed turn still has unfinished work or an unaccepted reply.", effects: .unknown)
        }
        let evidence = try await lane.terminalEvidence(forTurn: checkpoint.turnId, acceptedAt: checkpoint.acceptedAt)
        if evidence.hasReplyTerminal || (settlingAttention && evidence.hasTerminal) { return }
        throw ToolFailureError("The resumed turn has no confirmed completed or waiting terminal, so its checkpoint is kept.", effects: .unknown)
    }

    private func sweepAtLaunch() {
        guard let generation, sweepTask == nil else { return }
        let active = inFlight().union(resuming)
        sweepTask = Task(priority: .utility) { [self] in
            defer {
                sweepTask = nil
                NotificationCenter.default.post(RecoveryChanged())
                if self.generation != generation { sweepAtLaunch() }
            }
            let outcome = await AbandonedTurnReconciler(dataRoot: dataRoot).sweep(inFlightTurnIds: active)
            guard self.generation == generation, !Task.isCancelled else { return }
            let bySession = Dictionary(grouping: outcome.resumable.filter { !inFlight().contains($0.turnId) }, by: \.sessionId)
            for (session, checkpoints) in bySession {
                recoveringSessions.insert(session)
                Task { [self] in
                    defer {
                        recoveringSessions.remove(session)
                        NotificationCenter.default.post(RecoveryChanged())
                    }
                    let offers = Set(checkpoints.flatMap { $0.arrivalTurns() })
                    let ordered = checkpoints.sorted {
                        if offers.contains($0.turnId) != offers.contains($1.turnId) { return offers.contains($1.turnId) }
                        return $0.acceptedAt < $1.acceptedAt
                    }
                    for checkpoint in ordered {
                        guard self.generation == generation, !Task.isCancelled else { return }
                        do {
                            if offers.contains(checkpoint.turnId),
                               try TurnCheckpoint.read(dataRoot: dataRoot, sessionId: session, turnId: checkpoint.turnId) == nil { continue }
                            try await reconcile(sessionId: session, turnId: checkpoint.turnId)
                        } catch {
                            guard self.generation == generation, !Task.isCancelled else { return }
                            nativeLog("[turns] turn %@ could not be finished: %@", checkpoint.turnId, error.localizedDescription)
                        }
                    }
                }
            }
            if let failure = outcome.failure {
                OrganPulse.record("abandoned_turns", .failed, note: failure)
            } else {
                OrganPulse.record("abandoned_turns", found: outcome.reconciled.count,
                                  note: "\(outcome.resumable.count) resuming, \(outcome.reconciled.count) ended as cut off")
            }
        }
    }

}
