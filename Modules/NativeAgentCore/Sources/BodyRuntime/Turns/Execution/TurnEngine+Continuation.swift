import Foundation
import MindCore
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
import ProviderRouting
import NativeAgentShared
// Blueprint: | `TurnEngine+Continuation.swift` | Admit, resume and settle a retained turn continuation |

extension TurnEngine {
    nonisolated static func continuation(dataRoot: URL, runId: String?, sessionId: String?, surface: String, userMessage: String,
                                         fileAccess: String, capabilityProfile: String?, turn: Turn) throws -> DeskContinuation? {
        guard let runId, !runId.isEmpty else { return nil }
        let envelope = TurnEnvelope.current(turn: turn, surface: surface)
        guard case .object(let metadata) = envelope.persistedMetadata() else { throw DeskContinuationError.unavailable }
        let route = turn.replyRoute ?? envelope.deliveryRoute
        var reply: [String: JSONValue] = ["surface": .string(route?.surface ?? surface)]
        for (key, value) in [("destinationId", route?.destinationId), ("threadId", route?.threadId),
                             ("sourceKey", route?.sourceKey), ("replyTo", route?.replyTo),
                             ("correlationId", route?.correlationId), ("requesterUserId", route?.requesterUserId)] {
            if let value { reply[key] = .string(value) }
        }
        if route == nil, MindStream.boundThoughtID(turn) != nil { reply["unrouted"] = .bool(true) }
        var record = DeskContinuation(runID: runId, sessionID: sessionId, surface: surface,
                envelope: metadata, replyRoute: reply, remainingWork: userMessage, fileAccess: fileAccess,
                peerSources: turn.peerSteering?.checkpointSources, capabilityProfile: capabilityProfile,
                commandSignatureVerified: envelope.commandSignatureVerified, declaredRemote: envelope.declaredRemote,
                helperDefinition: try turn.standingBot.map { try JSONValue.fromEncodable($0) })
        record.ownWork = turn.ownWork
        record.lifeID = try DataRootLife.current(in: dataRoot)
        record.fileAccessCeiling = turn.fileAccessCeiling.intersecting(.init(fileAccess))
        return record
    }

    nonisolated static func untilStopped<T: Sendable>(_ flag: URL?, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        guard let flag else { return try await work() }
        if ChatCancelFlag.isRestarting || ChatCancelFlag.isRaised(flag) { throw CancellationError() }
        return try await withThrowingTaskGroup(of: T?.self) { group in
            group.addTask { try await work() }
            group.addTask {
                let changes = FileChangeEvents(paths: ChatCancelFlag.watchedPaths(flag))
                defer { changes.cancel() }
                for await _ in changes.stream where ChatCancelFlag.isRaised(flag) { break }
                return nil
            }
            group.addTask {
                let signals = NotificationCenter.default.invalidations(for: ChatCancelFlag.Interruption.self)
                if !ChatCancelFlag.isRestarting && !ChatCancelFlag.isRaised(flag) {
                    for await _ in signals where ChatCancelFlag.isRestarting || ChatCancelFlag.isRaised(flag) { break }
                }
                return nil
            }
            while let next = try await group.next() {
                if let value = next { group.cancelAll(); return value }
                if ChatCancelFlag.isRestarting || ChatCancelFlag.isRaised(flag) { group.cancelAll() }
            }
            throw CancellationError()
        }
    }

    nonisolated static func checkpoint(_ saved: DeskContinuation, turnId: String, sessionId: String,
                                       executing turn: Turn? = nil) throws -> TurnCheckpoint {
        var record = TurnCheckpoint(runId: saved.runID, turnId: turnId, sessionId: sessionId, surface: saved.surface,
            userMessage: saved.remainingWork, envelope: saved.envelope, replyRoute: saved.replyRoute,
            fileAccess: saved.fileAccess, capabilityProfile: saved.capabilityProfile, peerSources: saved.peerSources,
            commandSignatureVerified: saved.commandSignatureVerified, declaredRemote: saved.declaredRemote,
            helperDefinition: saved.helperDefinition, lifeID: saved.lifeID)
        if let turn {
            record.hiddenInput = turn.rows.hiddenInput
            record.modelAdmission = turn.admission
            record.modelSurface = turn.modelSurface
            record.replacementUserMessageID = turn.rows.replacementUserMessageID
            record.replacementAssistantMessageID = turn.rows.replacementAssistantMessageID
            if !turn.careWakes.isEmpty { record.careWakes = try JSONValue.fromEncodable(turn.careWakes) }
            record.careNumbers = turn[CareNumbers.self]?.shown
            record.attentionBatchID = MindStream.boundThoughtID(turn)
        }
        record.ownWork = saved.ownWork
        record.fileAccessCeiling = saved.fileAccessCeiling
        return record
    }

    struct ProviderMove: Error {
        let admission: ModelAdmission
        let progress: TurnCheckpoint
    }

    public func executeTurnWithStreamingToolLoop(
        surface: String = "chat", userMessage: String, sessionId: String? = nil,
        toolSessionId: String? = nil, runId: String? = nil,
        llm: any LLMClient,
        tools: any ToolDispatchClient, context: LazyContextBox,
        progress: ToolProgress? = nil,
        onDelivery: (@Sendable () async -> Void)? = nil,
        cancelFlagPath: URL? = nil, providerAdmission: (@Sendable () async throws -> Void)? = nil,
        fileAccess: String = "auto", capabilityProfile: String? = nil,
        turn: Turn, work: ChatTurnWork, call: LLMCall) async throws -> TurnEngineResult {
        let call = call.with(\.providerRecovery, ProviderRecovery())
        let heardID = sessionId == nil ? turn.id : turn.envelope?.answerExperienceID
        let effectiveProgress = ToolProgress { [remPinsDataRoot] event, receipt, invocationID in
            if let root = remPinsDataRoot, let heardID {
                switch event {
                case .delta, .toolUse, .toolResult, .notice, .thinking, .replyTextSettled, .shown:
                    ExperienceStore.record(root, heardID, [.append([.progress("working")], to: heardID)])
                case .final, .error, .writing, .unstartedStep, .proseKept: break
                }
            }
            await progress?(event, receipt: receipt, invocationID: invocationID)
        }
        let saved = try remPinsDataRoot.map { try Self.continuation(dataRoot: $0, runId: runId, sessionId: sessionId,
            surface: surface, userMessage: userMessage, fileAccess: fileAccess, capabilityProfile: capabilityProfile, turn: turn) } ?? nil
        let journal: DeskContinuationTurn?
        if let current = work.journal { journal = current }
        else if let root = remPinsDataRoot, let saved {
            journal = DeskContinuationTurn(store: DeskStore(dataRoot: root), record: saved)
        } else { journal = nil }
        let ownsJournal = await journal?.snapshot().runID == runId
        let checkpoint: TurnCheckpointWriter?
        var workerRecord: TurnCheckpoint?
        if let root = remPinsDataRoot, let saved, let owner = sessionId ?? runId.map({ "worker-" + $0 }),
           case let turnId = turn.id {
            let restarted = turn.resumingCheckpoint.flatMap { $0.runId == runId && $0.turnId == turnId ? $0 : nil }
            var record = try restarted ?? Self.checkpoint(saved, turnId: turnId, sessionId: owner, executing: turn)
            if record.modelAdmission == nil { record.modelAdmission = turn.admission }
            if sessionId == nil { workerRecord = record }
            checkpoint = TurnCheckpointWriter(record: record, dataRoot: root)
        } else { checkpoint = nil }
        let withdrawalWriter = surface == "chat" && sessionId != nil ? checkpoint : nil
        if let sessionId, let withdrawalWriter {
            await ChatTurnSteering.shared.bindWithdrawalWriter(withdrawalWriter, in: sessionId, turn: turn)
        }
        func settleWorker() {
            guard let workerRecord, let root = remPinsDataRoot else { return }
            do { try workerRecord.remove(dataRoot: root) }
            catch { nativeLog("A worker's checkpoint was not removed: %@", error.localizedDescription) }
        }
        return try await holding(work.with(\.checkpoint, checkpoint)) { work in
        return try await holding(work.with(\.journal, journal)) { work in
            let outcome: Result<TurnEngineResult, Error>
            let disposition: (state: DeskContinuation.State, reply: String, reason: String)
            do {
                let returned = try await TurnDispatchClosure.withTurn(dataRoot: remPinsDataRoot, turn: turn, afterReply: { $0.afterReply }) { turn in
                    try await Self.untilStopped(cancelFlagPath) { [self] in
                        try await executeContinuationTurnBody(
                            surface: surface, userMessage: userMessage, sessionId: sessionId,
                            toolSessionId: toolSessionId, runId: runId,
                            llm: llm, tools: tools,
                            context: context, progress: effectiveProgress, onDelivery: onDelivery,
                            cancelFlagPath: cancelFlagPath, providerAdmission: providerAdmission, turn: turn, work: work, call: call)
                    }
                }
                var result: TurnEngineResult
                if ChatCancelFlag.readFailure(cancelFlagPath) != nil {
                    result = TurnEngineResult(reply: returned.reply, modelUsed: returned.modelUsed, recalledIds: returned.recalledIds,
                        toolDispatches: returned.toolDispatches, elapsedMs: returned.elapsedMs, providerCallCount: returned.providerCallCount,
                        completionState: .incomplete, afterReply: returned.afterReply,
                        workingCommentaryCharacters: returned.workingCommentaryCharacters, terminalReason: .cancelled,
                        loopCounters: returned.loopCounters, cognitiveContextDelivered: returned.cognitiveContextDelivered)
                } else { result = returned }
                let reason = result.terminalReason ?? .incomplete
                let state: DeskContinuation.State
                switch reason {
                case .replyCompleted: state = .complete
                case .cancelled: state = .canceled
                default: state = .blocked
                }
                disposition = (state, result.reply, reason.rawValue)
                outcome = .success(result)
            } catch {
                let canceled = !ChatCancelFlag.interruptedForRestart(cancelFlagPath)
                    && (Task.isCancelled || ChatCancelFlag.isRaised(cancelFlagPath))
                disposition = (canceled ? .canceled : .ready, "", canceled ? "canceled" : "turn_interrupted")
                outcome = .failure(error)
            }
            await withdrawalWriter?.endWithdrawalAdmission()
            if case .failure(let error) = outcome, let moved = error as? ProviderHold.Moved {
                guard let checkpoint, sessionId != nil else { throw moved }
                throw ProviderMove(admission: moved.admission, progress: await checkpoint.record)
            }
            if ownsJournal, let journal {
                let record = await journal.snapshot()
                let completingSuccessor = disposition.state == .complete && record.resumeCount > 0 && record.pending.isEmpty
                if !completingSuccessor {
                    let peerSources = turn.peerSteering?.checkpointSources
                    try await settle {
                        try await journal.finish(state: disposition.state, reply: disposition.reply,
                            reason: disposition.reason, peerSources: peerSources)
                    }
                }
            }
            settleWorker()
            return try outcome.get()
        }
        }
    }
}
