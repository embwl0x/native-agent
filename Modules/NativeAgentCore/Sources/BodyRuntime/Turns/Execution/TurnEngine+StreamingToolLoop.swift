import Dispatch
import SenseCore
import MacNerves
import MindCore
import DeskCore
import Foundation
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import os
import NativeAgentShared
// Blueprint: | `TurnEngine+StreamingToolLoop.swift` | `TurnEngine`: `executeContinuationTurnBody` (the stem's loop: opens the agent's turn part and its `TurnStem` (`TurnEngine+StemOpening.swift`), drives the stem (`TurnEngine+StemEffects.swift`, `TurnEngine+StemModelRound.swift`) and settles the part's run); `joinedProse`; `took` is the after-turn line, and each part called records its rounds |

extension TurnEngine {
    func executeContinuationTurnBody(
        surface: String = "chat",
        userMessage: String,
        sessionId: String? = nil,
        toolSessionId: String? = nil,
        runId: String? = nil,
        llm: any LLMClient,
        tools: any ToolDispatchClient,
        context: LazyContextBox,
        progress: ToolProgress? = nil,
        onDelivery: (@Sendable () async -> Void)? = nil,
        cancelFlagPath: URL? = nil,
        providerAdmission: (@Sendable () async throws -> Void)? = nil,
        turn: Turn, work: ChatTurnWork, call: LLMCall
    ) async throws -> TurnEngineResult {
        let partRounds = AbilityRounds()
        return try await holding(turn.with(\.userText, userMessage).with(\.abilityRounds, partRounds)) { turn in
        try await holding(work.with(\.senseReads, work.senseReads ?? SenseTurnReads())) { work in
        if context.opening.userMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && context.opening.imageBlocks.isEmpty {
            throw TurnEngineError.emptyMessage
        }
        let startNs = DispatchTime.now().uptimeNanoseconds
        var dispatchTrace = ContextStageTrace(turn: turn)
        let restarted = turn.resumingCheckpoint.flatMap {
            $0.runId == runId && $0.turnId == turn.id ? $0 : nil
        }
        let reading = turn.with(\.verifiedSessionID, sessionId ?? turn.verifiedSessionID)
        let looks = await WorkLooks.open(surface: surface, session: sessionId, tools: tools, turn: reading, work: work)
        let ground = AnswerGround.open(surface: surface, session: sessionId, tools: tools, turn: reading, work: work)
        defer {
            looks?.stop()
            ground?.cancel()
        }
        let stem: TurnStem, inFlight: Bool
        do {
            var part = try await TurnProgram(dataRoot: remPinsDataRoot ?? defaultDataRoot(), surface: surface, stop: cancelFlagPath,
                                          context: context, log: restarted?.log ?? [], turn: turn, deadlines: work.deadlines)
            do {
                var opening = turn
                if restarted == nil, let wake = turn[WorkConversation.Wake.self], wake.repeatingRead, let looks,
                   await looks.stillWaiting(), !turn.untrustedSteering, turn.attended == nil,
                   let current = try await DeskStore(dataRoot: turn.dataRoot).liveState().items.first(where: { $0.handle == wake.item.handle }),
                   current.stands(as: wake.item), let sessionId,
                   !ChatTurnSteering.hasPending(sessionId), !ChatTurnSteering.hasPersonWaiting(sessionId) {
                    opening.attended = .object(["noop": .object(["silent": .bool(true)])])
                }
                inFlight = try await openPart(&part, gathered: context.opening, surface: surface, turn: opening)
                stem = try await openStem(part: part, dispatchTrace: &dispatchTrace, surface: surface, userMessage: userMessage,
                    sessionId: sessionId, toolSessionId: toolSessionId, runId: runId, llm: llm, tools: tools, gathered: context.opening,
                    progress: progress, onDelivery: onDelivery, cancelFlagPath: cancelFlagPath, providerAdmission: providerAdmission,
                    startNs: startNs, restarted: restarted, turn: turn, work: work, call: call, partRounds: partRounds)
            } catch {
                var status = Task.isCancelled || ChatCancelFlag.isRaised(cancelFlagPath) || error is CancellationError ? "stopped" : "error"
                if case TurnEngineError.streamCancelled = error { status = "stopped" }
                settleTurnProgram(part, rounds: partRounds, status: status, turn: turn)
                part.tellAgent()
                throw error
            }
        }
        stem.looks = looks
        stem.ground = ground
        defer { stem.part.tellAgent() }
        do {
        do {
        defer { turn.observation?.record(stem.tally.counters, dispatches: stem.tally.dispatches, reply: stem.voice.visibleText) }
        if let restarted { try await replayRestart(stem, restarted, inFlight: inFlight) }
        guard let result = try await drive(stem) else {
            throw TurnEngineError.turnPartFailed("Its steps ended the turn without a reply.end.")
        }
        await stem.wire.bookkeeping.value
        let reason = result.resolvedTerminalReason(dataRoot: remPinsDataRoot)
        settleTurnProgram(stem.part, rounds: partRounds,
            status: reason == .replyCompleted || reason.state == .waiting ? "ok" : reason == .cancelled ? "stopped" : "error", turn: turn)
        return result
        } catch {
            await stem.wire.bookkeeping.value
            throw error
        }
        } catch {
            if ChatCancelFlag.interruptedForRestart(cancelFlagPath) {
                await work.checkpoint?.capture(prose: stem.voice.retainedProse,
                    commentaryCharacters: stem.voice.workingCommentaryCharacters, log: stem.part.log, turn: turn)
            }
            var status = Task.isCancelled || ChatCancelFlag.isRaised(cancelFlagPath) || error is CancellationError ? "stopped" : "error"
            if case TurnEngineError.streamCancelled = error { status = "stopped" }
            if error is ProviderHold.Moved { status = "stopped" }
            settleTurnProgram(stem.part, rounds: partRounds, status: status, turn: turn)
            throw error
        }
        }
        }
    }

    func settleTurnProgram(_ part: TurnProgram, rounds partRounds: AbilityRounds, status: String, turn: Turn) {
        do {
            let store = AbilityStore(dataRoot: remPinsDataRoot ?? defaultDataRoot())
            do { try store.recordRun(id: TurnProgram.id, version: part.version,
                receipt: .object(["status": .string(status), "reason": .string(status == "stopped" ? "cancelled" : "")]), turn: turn) }
            catch { nativeLog("The turn program's run was not recorded: %@", error.localizedDescription) }
            for (version, rounds) in try partRounds.take().sorted(by: { ($0.key.id, $0.key.key) < ($1.key.id, $1.key.key) }) {
                do { try store.recordRounds(id: version.id, version: version.key, rounds: rounds, turn: turn) }
                catch { nativeLog("The agent's part %@'s rounds were not recorded: %@", version.id, error.localizedDescription) }
            }
        } catch { nativeLog("This turn's ability rounds were not recorded: %@", error.localizedDescription) }
    }

    nonisolated static func took(rounds: Int, tokens: Int?, seconds: Int, repeated: (call: String, count: Int)) -> String {
        let amount: String
        if let tokens {
            amount = unsafe tokens >= 1_000_000 ? String(format: "%.1fM", Double(tokens) / 1_000_000)
                : tokens >= 1_000 ? "\(tokens / 1_000)k" : "\(tokens)"
        } else { amount = "unavailable" }
        var line = "This took \(rounds) round\(rounds == 1 ? "" : "s")" + (tokens == nil ? ", token usage unavailable" : ", \(amount) tokens")
            + (seconds < 90 ? ", \(seconds) seconds" : ", \(Int((Double(seconds) / 60).rounded())) minutes")
        if repeated.count > 1 { line += "; \(repeated.count) rounds in a row called \(repeated.call)" }
        return line + "."
    }

    nonisolated static func joinedProse(_ head: String, _ tail: String) -> String {
        let head = String(head[..<(head.lastIndex { !$0.isWhitespace }.map(head.index(after:)) ?? head.startIndex)])
        let tail = tail.trimmingCharacters(in: .whitespacesAndNewlines)
        return head.isEmpty || tail.isEmpty ? head + tail : head + "\n\n" + tail
    }
}
