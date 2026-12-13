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
    private var prepare: (@Sendable (TurnCheckpoint) async throws -> Void)?
    private var saveStoppedReply: (@Sendable (TurnCheckpoint) async throws -> Void)?
    private var resume: (@Sendable (TurnCheckpoint, Bool) async throws -> Void)?

    package nonisolated init(dataRoot: URL, traceBus: TurnTraceBus) {
        self.dataRoot = dataRoot
        self.traceBus = traceBus
    }

    private func inFlight() -> Set<String> { Set(ChatCancelFlag.inFlightTurns(dataRoot: dataRoot).map(\.turnId)) }

    package func arm(prepare: @escaping @Sendable (TurnCheckpoint) async throws -> Void,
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
                let root = dataRoot.appendingPathComponent("chat/session_state")
                for session in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    where try session.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
                    && session.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true {
                    try Task.checkCancellation()
                    try await reconcile(sessionId: session.lastPathComponent, turnId: "", userAuthorized: userAuthorized)
                }
                try Task.checkCancellation()
                await RepairOwed.settle(dataRoot, operation: AbandonedTurnReconciler.operation(sessionId: sessionId, turnId: turnId),
                    evidence: .init(source: "chat/session_state", id: "reconciled")).value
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
                await RepairOwed.settle(dataRoot, operation: AbandonedTurnReconciler.operation(sessionId: sessionId, turnId: turnId),
                    evidence: .init(source: AbandonedTurnReconciler.owner(sessionId: sessionId, turnId: turnId), id: sessionId)).value
                return
            }
            let checkpoint = try TurnCheckpoint.read(dataRoot: dataRoot, sessionId: sessionId, turnId: turnId)
            let lane = TurnTracePersistLane(dataRootOverride: dataRoot)
            let evidence = try await lane.terminalEvidence(forTurn: turnId, acceptedAt: checkpoint?.acceptedAt)
            try Task.checkCancellation()
            if let checkpoint {
                try await prepare(checkpoint)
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
                guard evidence.hasTerminal else { throw CocoaError(.fileNoSuchFile) }
            }
            await RepairOwed.settle(dataRoot, operation: "turn.reconcile:" + turnId,
                evidence: .init(source: "experiences/experiences.sqlite", id: turnId)).value
        } catch is CancellationError {
            throw CancellationError()
        } catch is UnknownTurn {
            throw ToolFailureError("No checkpoint or retained trace was found for turn \(turnId). "
                + "An owed repair names its own turn in its next call; make that call as written.", effects: .none)
        } catch {
            AbandonedTurnReconciler.owe(dataRoot: dataRoot, sessionId: sessionId, turnId: turnId,
                detail: error.localizedDescription)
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
        throw ToolFailureError("The resumed turn has no confirmed completed or waiting terminal; recovery remains owed.", effects: .unknown)
    }

    private func sweepAtLaunch() {
        guard let generation, sweepTask == nil else { return }
        let active = inFlight().union(resuming)
        sweepTask = Task(priority: .utility) { [self] in
            defer {
                sweepTask = nil
                if self.generation != generation { sweepAtLaunch() }
            }
            let outcome = await AbandonedTurnReconciler(dataRoot: dataRoot).sweep(inFlightTurnIds: active)
            guard self.generation == generation, !Task.isCancelled else { return }
            let bySession = Dictionary(grouping: outcome.resumable.filter { !inFlight().contains($0.turnId) }, by: \.sessionId)
            for (_, checkpoints) in bySession {
                Task { [self] in
                    for checkpoint in checkpoints.sorted(by: { $0.acceptedAt < $1.acceptedAt }) {
                        guard self.generation == generation, !Task.isCancelled else { return }
                        do {
                            try await reconcile(sessionId: checkpoint.sessionId, turnId: checkpoint.turnId)
                        } catch {
                            guard self.generation == generation, !Task.isCancelled else { return }
                            OrganPulse.record("abandoned_turns", .failed,
                                note: "Turn \(checkpoint.turnId) still owes recovery: \(error.localizedDescription)")
                        }
                    }
                }
            }
            if let failure = outcome.failure {
                OrganPulse.record("abandoned_turns", .failed, note: failure)
            } else {
                OrganPulse.record("abandoned_turns", found: outcome.reconciled.count,
                                  note: "\(outcome.resumable.count) resuming, \(outcome.reconciled.count) without a checkpoint owe recovery")
            }
            guard !outcome.reconciled.isEmpty else { return }
            FileHandle.standardError.write(
                Data(
                    ("AbandonedTurnReconciler: wrote \(outcome.reconciled.count) unfinished"
                        + " repair obligation(s) across \(outcome.acceptedScanned) accepted turn(s)\n").utf8
                )
            )
        }
    }

}
