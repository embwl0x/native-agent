import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AbandonedTurnReconciler.swift` | Discovers earlier or stopped turns, verifies terminals, retires checkpoints, ends as cut off a turn that kept nothing to finish it from, and advances the cursor |

public struct AbandonedTurnReconciler: Sendable {
    public static let maximumAcceptedPerPass = 2_000
    public static let maximumWritesPerPass = 25

    public static let processEpoch = Date()

    private static let cursorKind = "turn.reconciliation.cursor"
    private let dataRoot: URL
    private let lane: TurnTracePersistLane

    public init(dataRoot: URL) {
        self.dataRoot = dataRoot
        self.lane = TurnTracePersistLane(dataRootOverride: dataRoot)
    }

    public struct Outcome: Sendable, Equatable {
        public let acceptedScanned: Int
        public let reconciled: [String]
        public let resumable: [TurnCheckpoint]
        public let failure: String?

        public init(acceptedScanned: Int, reconciled: [String],
                    resumable: [TurnCheckpoint] = [], failure: String? = nil) {
            self.acceptedScanned = acceptedScanned
            self.reconciled = reconciled
            self.resumable = resumable
            self.failure = failure
        }
    }

    private struct Accepted {
        let ts: Date
        let sessionId: String?
    }

    func settleCheckpoint(
        _ checkpoint: TurnCheckpoint,
        evidence: (hasTerminal: Bool, hasReplyTerminal: Bool, confirmsCheckpointProse: Bool, hasTrace: Bool, state: TurnTraceEvent.TerminalState?),
        saveStoppedReply: (@Sendable (TurnCheckpoint) async throws -> Void)? = nil
    ) async throws -> Bool {
        let attentionOwed = try Attention.requiresSettlement(checkpoint, dataRoot: dataRoot)
        let needsProse = !checkpoint.canRetire(confirmingProse: evidence.confirmsCheckpointProse)
        let reason: String? = if !evidence.hasTerminal || needsProse {
            try checkpoint.stoppedReason ?? ChatCancelFlag.stoppedReason(dataRoot: dataRoot, sessionId: checkpoint.sessionId, runId: checkpoint.runId)
        } else { nil }
        if let reason {
            if needsProse && saveStoppedReply == nil { return false }
            return try await settle { [self] in
                if needsProse, let saveStoppedReply { try await saveStoppedReply(checkpoint) }
                if evidence.hasTerminal {
                    if attentionOwed { return false }
                    return try await retireUnlessRedelivering(checkpoint, hasReplyTerminal: evidence.hasReplyTerminal,
                        confirmsCheckpointProse: evidence.confirmsCheckpointProse || needsProse)
                }
                var terminal = TurnTraceEvent(turnId: checkpoint.turnId, ts: checkpoint.updatedAt, kind: "turn.cancelled",
                    sessionId: checkpoint.sessionId, surface: checkpoint.surface, destinationId: nil, threadId: nil,
                    payload: .object(["status": .string("stopped"), "terminalReason": .string(reason),
                        "observedBy": .string("terminal_reconciliation")]), turn: nil)
                if needsProse { terminal = terminal.confirmingCheckpointProse() }
                if try await lane.appendGuarded(terminal) {
                    if attentionOwed { return false }
                    return try await retireUnlessRedelivering(checkpoint, hasReplyTerminal: terminal.isReplyTerminal,
                        confirmsCheckpointProse: terminal.confirmsCheckpointProse)
                }
                let winner = try await lane.terminalEvidence(forTurn: checkpoint.turnId, acceptedAt: checkpoint.acceptedAt)
                guard winner.hasTerminal else {
                    throw PersistenceCoreError.ioFailure("The settled terminal is no longer available. The checkpoint is kept.")
                }
                if attentionOwed { return false }
                return try await retireUnlessRedelivering(checkpoint, hasReplyTerminal: winner.hasReplyTerminal,
                    confirmsCheckpointProse: winner.confirmsCheckpointProse || needsProse)
            }
        }
        guard evidence.hasTerminal, !attentionOwed else { return false }
        return try await retireUnlessRedelivering(checkpoint, hasReplyTerminal: evidence.hasReplyTerminal,
            confirmsCheckpointProse: evidence.confirmsCheckpointProse)
    }

    private func retireUnlessRedelivering(
        _ checkpoint: TurnCheckpoint, hasReplyTerminal: Bool, confirmsCheckpointProse: Bool
    ) async throws -> Bool {
        guard checkpoint.canRetire(confirmingProse: confirmsCheckpointProse) else {
            throw PersistenceCoreError.ioFailure("The terminal does not confirm that the checkpoint's partial reply was saved. The checkpoint still holds it.")
        }
        if checkpoint.deliveryPending, checkpoint.hasRedeliveryOwner, hasReplyTerminal { return false }
        if checkpoint.deliveryPending, !checkpoint.hasRedeliveryOwner {
            let retired = TurnTraceEvent(turnId: checkpoint.turnId, kind: "turn.checkpoint_retired",
                sessionId: checkpoint.sessionId, surface: checkpoint.surface,
                payload: .object(["reason": .string("no_redelivery_owner")]), turn: nil)
            let wrote = try await lane.appendGuarded(retired) { events in
                events.contains { $0.kind == retired.kind && $0.turnId == retired.turnId }
            }
            if wrote { await TurnTraceBus.shared.deliverToSubscribers(retired) }
        }
        try checkpoint.remove(dataRoot: dataRoot)
        return true
    }

    @discardableResult
    @concurrent public func sweep(inFlightTurnIds: Set<String> = []) async -> Outcome {
        let today = Date()
        var accepted: [String: Accepted] = [:]
        var persistenceFailures: [String] = []
        var scannedSeq: Int64?
        do {
            let cursor = try await persistedCursor()
            let read = try await lane.events(.init(kinds: ["turn.accepted"], after: cursor, limit: Self.maximumAcceptedPerPass))
            if !read.isClean {
                persistenceFailures.append("Turn recovery discovery has \(read.unreadable) unreadable accepted details.")
            }
            for event in read.events {
                guard !event.turnId.isEmpty, event.turnId != "unknown" else {
                    persistenceFailures.append("An accepted detail has no turn identity.")
                    continue
                }
                if accepted[event.turnId] == nil { accepted[event.turnId] = Accepted(ts: event.ts, sessionId: event.sessionId) }
            }
            scannedSeq = read.lastSeq
        } catch {
            persistenceFailures.append("Turn recovery scan coverage is unavailable: \(error.localizedDescription)")
        }

        var written: [String] = []
        var writeAttempts = 0
        var deferred = false
        var resumable: [TurnCheckpoint] = []
        var checkpoints: [String: TurnCheckpoint] = [:]
        var unreadable: Set<String> = []
        let waits: (String) -> Bool = { inFlightTurnIds.contains($0) || accepted[$0].map { $0.ts >= Self.processEpoch } == true }
        do {
            let found = try TurnCheckpoint.unfinished(dataRoot: dataRoot)
            for (sessionId, error) in found.unread {
                unreadable.insert(sessionId)
                persistenceFailures.append("\(Self.owner(sessionId: sessionId, turnId: "")) could not be read: \(error.localizedDescription)")
            }
            for (sessionId, turnId) in found.turns {
                do {
                    guard let checkpoint = try TurnCheckpoint.read(dataRoot: dataRoot, sessionId: sessionId, turnId: turnId)
                    else { continue }
                    checkpoints[turnId] = checkpoint
                    if accepted[turnId] == nil {
                        accepted[turnId] = Accepted(ts: checkpoint.acceptedAt, sessionId: checkpoint.sessionId)
                    }
                } catch is TurnCheckpoint.Damaged where !waits(turnId) {
                    do {
                        try await endUnreadable(turnId: turnId, sessionId: sessionId, at: accepted[turnId]?.ts ?? today)
                        accepted[turnId] = nil
                        written.append(turnId)
                    } catch {
                        unreadable.insert(sessionId)
                        persistenceFailures.append("\(Self.owner(sessionId: sessionId, turnId: "")) could not be read: \(error.localizedDescription)")
                    }
                } catch {
                    unreadable.insert(turnId)
                    deferred = true
                    nativeLog("[turns] %@ could not be read: %@", Self.owner(sessionId: sessionId, turnId: turnId), error.localizedDescription)
                }
            }
        } catch {
            return Outcome(acceptedScanned: accepted.count, reconciled: written, failure: "chat/session_state could not be read: \(error.localizedDescription)")
        }
        let delivered = Set(checkpoints.values.flatMap { checkpoint -> Set<String> in
            guard let pending = checkpoint.pendingMessageRuns else { return [] }
            return checkpoint.arrivalTurns(among: pending)
        })
        let candidates = accepted
            .filter { !inFlightTurnIds.contains($0.key)
                && !unreadable.contains($0.key) && !unreadable.contains($0.value.sessionId ?? "") }
            .sorted {
                if (checkpoints[$0.key] != nil) != (checkpoints[$1.key] != nil) { return checkpoints[$0.key] != nil }
                return $0.value.ts < $1.value.ts
            }
        if accepted.keys.contains(where: { inFlightTurnIds.contains($0) }) { deferred = true }
        for (turnId, row) in candidates {
            guard !Task.isCancelled else { deferred = true; break }
            guard row.ts < Self.processEpoch || checkpoints[turnId]?.stoppedReason != nil else {
                deferred = true
                continue
            }
            let checkpoint = checkpoints[turnId]
            if let checkpoint {
                if delivered.contains(turnId) { continue }
                if checkpoint.pendingMessageRuns != nil { resumable.append(checkpoint); continue }
            }
            let evidence: (hasTerminal: Bool, hasReplyTerminal: Bool, confirmsCheckpointProse: Bool,
                           hasTrace: Bool, state: TurnTraceEvent.TerminalState?)
            do { evidence = try await lane.terminalEvidence(forTurn: turnId, acceptedAt: checkpoint?.acceptedAt) }
            catch is TurnTracePersistLane.TraceExpired {
                if let checkpoint { resumable.append(checkpoint) }
                continue
            } catch {
                if checkpoint == nil { persistenceFailures.append("Cannot check turn \(turnId)'s terminal: \(error)") }
                else {
                    deferred = true
                    nativeLog("[turns] turn %@'s ending could not be read: %@", turnId, error.localizedDescription)
                }
                continue
            }
            if let checkpoint {
                do {
                    if try await settleCheckpoint(checkpoint, evidence: evidence) {
                        if !evidence.hasTerminal { written.append(turnId) }
                    } else {
                        resumable.append(checkpoint)
                    }
                } catch {
                    deferred = true
                    nativeLog("[turns] turn %@ could not be settled: %@", turnId, error.localizedDescription)
                }
                continue
            }
            guard !evidence.hasTerminal else { continue }
            guard writeAttempts < Self.maximumWritesPerPass else { deferred = true; break }
            writeAttempts += 1
            do {
                try await endCutOff(turnId: turnId, sessionId: row.sessionId, at: row.ts, reason: "no_checkpoint")
                written.append(turnId)
            } catch { persistenceFailures.append("Turn \(turnId) could not be ended as cut off: \(error)") }
        }
        if persistenceFailures.isEmpty, !deferred, let scannedSeq {
            do { try await writeCursor(seq: scannedSeq, at: today) }
            catch { persistenceFailures.append("Turn recovery cursor could not be recorded: \(error.localizedDescription)") }
        }
        return Outcome(acceptedScanned: accepted.count, reconciled: written, resumable: resumable,
                       failure: persistenceFailures.isEmpty ? nil : persistenceFailures.joined(separator: "\n"))
    }

    func endCutOff(turnId: String, sessionId: String?, at: Date, reason: String) async throws {
        _ = try await lane.appendGuarded(TurnTraceEvent(turnId: turnId, ts: at, kind: "turn.failed", sessionId: sessionId, surface: nil,
            destinationId: nil, threadId: nil, payload: .object(["status": .string(TurnTraceEvent.TerminalState.interrupted.rawValue),
                "terminalReason": .string(reason), "observedBy": .string("terminal_reconciliation")]), turn: nil))
    }

    func endUnreadable(turnId: String, sessionId: String, at: Date) async throws {
        try await endCutOff(turnId: turnId, sessionId: sessionId, at: at, reason: "unreadable_checkpoint")
        try TurnCheckpoint.setAside(dataRoot: dataRoot, sessionId: sessionId, turnId: turnId)
    }

    package static func owner(sessionId: String, turnId: String) -> String {
        "chat/session_state/" + sessionId + (turnId.isEmpty ? "" : "/turn-\(turnId).json")
    }

    public static func repairCall(sessionId: String, turnId: String) -> String {
        ToolFailureError.call("app", ["action": .string("turn.reconcile"),
            "args": .object(["session_id": .string(sessionId), "turn_id": .string(turnId)])])
    }

    private func persistedCursor() async throws -> Int64? {
        let read = try await lane.events(.init(subjects: [""], kinds: [Self.cursorKind], limit: 1, newestFirst: true))
        guard read.isClean else { throw CocoaError(.fileReadCorruptFile) }
        guard let event = read.events.first else { return nil }
        guard case .object(let fields) = event.payload, case .int(let seq)? = fields["lastSeq"] else {
            throw PersistenceCoreError.ioFailure("Turn recovery cursor has no readable lastSeq; unreviewed work remains pending.")
        }
        return seq
    }

    private func writeCursor(seq: Int64, at: Date) async throws {
        try await lane.appendChecked(TurnTraceEvent(turnId: "unknown", ts: at, kind: Self.cursorKind,
            payload: .object(["lastSeq": .int(seq)]), turn: nil))
    }
}
