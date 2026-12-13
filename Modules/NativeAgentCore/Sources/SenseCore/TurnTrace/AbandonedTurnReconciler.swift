import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AbandonedTurnReconciler.swift` | Discovers earlier or stopped turns, verifies terminals, retires checkpoints and advances the cursor |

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
            let needsReply = needsProse && checkpoint.stoppedReason == nil
            if needsReply && saveStoppedReply == nil { return false }
            return try await settle { [self] in
                if needsReply, let saveStoppedReply { try await saveStoppedReply(checkpoint) }
                if evidence.hasTerminal {
                    if attentionOwed { return false }
                    return try await retireUnlessRedelivering(checkpoint, hasReplyTerminal: evidence.hasReplyTerminal,
                        confirmsCheckpointProse: evidence.confirmsCheckpointProse || needsReply)
                }
                var terminal = TurnTraceEvent(turnId: checkpoint.turnId, ts: checkpoint.updatedAt, kind: "turn.cancelled",
                    sessionId: checkpoint.sessionId, surface: checkpoint.surface, destinationId: nil, threadId: nil,
                    payload: .object(["status": .string("stopped"), "terminalReason": .string(reason),
                        "observedBy": .string("terminal_reconciliation")]), turn: nil)
                if needsReply { terminal = terminal.confirmingCheckpointProse() }
                if try await lane.appendGuarded(terminal) {
                    if attentionOwed { return false }
                    return try await retireUnlessRedelivering(checkpoint, hasReplyTerminal: terminal.isReplyTerminal,
                        confirmsCheckpointProse: terminal.confirmsCheckpointProse)
                }
                let winner = try await lane.terminalEvidence(forTurn: checkpoint.turnId, acceptedAt: checkpoint.acceptedAt)
                guard winner.hasTerminal else {
                    throw PersistenceCoreError.ioFailure("The settled terminal is no longer available. The checkpoint is still owed.")
                }
                if attentionOwed { return false }
                return try await retireUnlessRedelivering(checkpoint, hasReplyTerminal: winner.hasReplyTerminal,
                    confirmsCheckpointProse: winner.confirmsCheckpointProse || needsReply)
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
        do {
            let root = dataRoot.appendingPathComponent("chat/session_state")
            if FileManager.default.fileExists(atPath: root.path) {
                for session in try FileManager.default.contentsOfDirectory(at: root,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) {
                    let sessionId = session.lastPathComponent
                    do {
                        let values = try session.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                        guard values.isDirectory == true, values.isSymbolicLink != true else { continue }
                        for turnId in try TurnCheckpoint.turnIds(dataRoot: dataRoot, sessionId: sessionId) {
                            do {
                                guard let checkpoint = try TurnCheckpoint.read(dataRoot: dataRoot, sessionId: sessionId, turnId: turnId)
                                else { continue }
                                checkpoints[turnId] = checkpoint
                                if accepted[turnId] == nil {
                                    accepted[turnId] = Accepted(ts: checkpoint.acceptedAt, sessionId: checkpoint.sessionId)
                                }
                            } catch {
                                unreadable.insert(turnId)
                                let detail = """
                                    Turn checkpoint is unreadable; repair chat/session_state/\(sessionId)/turn-\(turnId).json before \
                                    resuming: \(error)
                                    """
                                persistenceFailures.append(detail)
                                Self.owe(dataRoot: dataRoot, sessionId: sessionId, turnId: turnId, detail: detail)
                            }
                        }
                    } catch {
                        unreadable.insert(sessionId)
                        let detail = "Turn checkpoint is unreadable; repair chat/session_state/\(sessionId) before resuming: \(error)"
                        persistenceFailures.append(detail)
                        Self.owe(dataRoot: dataRoot, sessionId: sessionId, turnId: "", detail: detail)
                    }
                }
            }
        } catch {
            let detail = "Turn checkpoint is unreadable; repair chat/session_state before resuming: \(error)"
            Self.owe(dataRoot: dataRoot, sessionId: "", turnId: "", detail: detail)
            return Outcome(acceptedScanned: accepted.count, reconciled: [], failure: detail)
        }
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
            let evidence: (hasTerminal: Bool, hasReplyTerminal: Bool, confirmsCheckpointProse: Bool,
                           hasTrace: Bool, state: TurnTraceEvent.TerminalState?)
            do { evidence = try await lane.terminalEvidence(forTurn: turnId, acceptedAt: checkpoint?.acceptedAt) }
            catch {
                let detail = "Cannot check turn \(turnId)'s terminal: \(error)"
                persistenceFailures.append(detail)
                Self.owe(dataRoot: dataRoot, sessionId: row.sessionId ?? "unknown", turnId: turnId, detail: detail)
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
                    let detail = "Cannot reconcile checkpoint \(turnId): \(error)"
                    persistenceFailures.append(detail)
                    Self.owe(dataRoot: dataRoot, sessionId: checkpoint.sessionId, turnId: turnId, detail: detail)
                }
                continue
            }
            guard !evidence.hasTerminal else { continue }
            let id = "turn-recovery:" + turnId
            let owedSession = row.sessionId ?? "unknown"
            let kept: @Sendable () async throws -> Bool = { [dataRoot] in
                let store = ExperienceStore.at(dataRoot)
                if try await store.experience(id) != nil { return true }
                return try await RepairOwed.openDebt(store, operation: Self.operation(sessionId: owedSession, turnId: turnId),
                                                     owner: Self.owner(sessionId: owedSession, turnId: turnId)) != nil
            }
            do {
                if try await kept() {
                    written.append(turnId)
                    continue
                }
            } catch {
                persistenceFailures.append("Turn \(turnId)'s recovery obligation is unreadable: \(error)")
                continue
            }
            guard writeAttempts < Self.maximumWritesPerPass else { deferred = true; break }
            writeAttempts += 1
            await Self.owe(dataRoot: dataRoot, sessionId: owedSession, turnId: turnId,
                detail: """
                    The accepted turn has no saved checkpoint or confirmed terminal. Restore its checkpoint from retained evidence before resuming; do not \
                    repeat uncertain effects.
                    """, id: id).value
            do {
                guard try await kept() else { throw CocoaError(.fileWriteUnknown) }
                written.append(turnId)
            } catch { persistenceFailures.append("Turn recovery could not keep its repair obligation: \(error)") }
        }
        if persistenceFailures.isEmpty, !deferred, let scannedSeq {
            do { try await writeCursor(seq: scannedSeq, at: today) }
            catch { persistenceFailures.append("Turn recovery cursor could not be recorded: \(error.localizedDescription)") }
        }
        return Outcome(acceptedScanned: accepted.count, reconciled: written, resumable: resumable,
                       failure: persistenceFailures.isEmpty ? nil : persistenceFailures.joined(separator: "\n"))
    }

    static func operation(sessionId: String, turnId: String) -> String {
        "turn.reconcile:" + (turnId.isEmpty ? "session:" + sessionId : turnId)
    }

    static func owner(sessionId: String, turnId: String) -> String {
        "chat/session_state/" + sessionId + (turnId.isEmpty ? "" : "/turn-\(turnId).json")
    }

    public static func repairCall(sessionId: String, turnId: String) -> String {
        ToolFailureError.call("app", ["action": .string("turn.reconcile"),
            "args": .object(["session_id": .string(sessionId), "turn_id": .string(turnId)])])
    }

    @discardableResult
    static func owe(dataRoot: URL, sessionId: String, turnId: String, detail: String, id: String = UUID().uuidString) -> Task<Void, Never> {
        RepairOwed.owe(dataRoot, id: id, kind: .run,
            evidence: [.init(source: "experiences/experiences.sqlite", id: turnId)], operation: operation(sessionId: sessionId, turnId: turnId),
            owner: owner(sessionId: sessionId, turnId: turnId), words: detail,
            nextCall: repairCall(sessionId: sessionId, turnId: turnId))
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
