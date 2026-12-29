import Dispatch
import MacNerves
import NativeAgentShared
import Foundation
import NativeAgentCore
import PersistenceCore
import MindCore
import ProviderRouting
import DeskCore
import SenseCore
// Blueprint: | `TurnEngine+ToolLoop.swift` | Prepare offered-call dispatch, queue stopped runs and settle replies and waits |




extension TurnContext {
    func withToolSchemas(_ newSchemas: [LLMToolSchema]) -> TurnContext {
        var copy = self
        copy.toolSchemas = newSchemas
        return copy
    }
}


extension TurnEngine {

    static func appendStructuredUserNudge(_ text: String, to conversation: inout [LLMMessage]) {
        ConversationPrefixSeeding.appendUserText(text, to: &conversation)
    }

    func finishReplyTurn(
        reply: String,
        ctx: TurnContext,
        dispatches: [TurnEngineResult.ToolDispatchRecord],
        startNs: UInt64,
        providerCallCount: Int,
        userMessage: String,
        sessionId: String?,
        surface: String,
        workingCommentaryCharacters: Int? = nil,
        completionState: TurnEngineResult.CompletionState = .completed,
        afterTurn: Bool = true,
        took: String? = nil,
        shown: ShownRecall?,
        turn: Turn, work: ChatTurnWork
    ) async -> TurnEngineResult {
        let recalledIds = ctx.resolvedRecalledIds
        var held: AfterReply? = nil
        if afterTurn {
            held = deferMemoryPromotion(
                userMessage: userMessage,
                assistantMessage: reply,
                toolDispatches: dispatches,
                sessionId: sessionId,
                surface: surface,
                took: took,
                recalled: completionState == .completed ? shown : nil,
                turn: turn, work: work)
        }
        let endNs = DispatchTime.now().uptimeNanoseconds
        let elapsedMs = Int((endNs &- startNs) / 1_000_000)
        return TurnEngineResult(
            reply: reply,
            modelUsed: ctx.modelId,
            recalledIds: recalledIds,
            toolDispatches: dispatches,
            elapsedMs: elapsedMs,
            providerCallCount: providerCallCount,
            completionState: completionState,
            afterReply: held,
            workingCommentaryCharacters: workingCommentaryCharacters
        )
    }

    func queueStoppedRuns(dispatches: [TurnEngineResult.ToolDispatchRecord], surface: String, turn: Turn) async {
        guard let root = remPinsDataRoot else { return }
        let store = DeskStore(dataRoot: root)
        let origin = turn.originPrincipal
        let steer = PeerDataTaint.carried(turn: turn, surface: surface)
        var stopped: [String: String] = [:]
        for dispatch in dispatches where dispatch.name == "app" {
            guard case .string(let action)? = dispatch.input["action"],
                  action.hasPrefix("authored.") || ["ability.resume", "skill.run", "skill.resume"].contains(action),
                  case .object(let outer) = dispatch.result else { continue }
            let isResume = ["ability.resume", "skill.resume"].contains(action)
            let receipt = if !isResume, outer["resume"] == nil, let inner = outer["result"]?.objectValue { inner } else { outer }
            if isResume, let predecessor = receipt["consumed_run_id"]?.stringValue { stopped.removeValue(forKey: predecessor) }
            if case .object(let resume)? = receipt["resume"], case .string(let run)? = resume["run_id"],
               case .string(let skill)? = receipt["name"] {
                if isResume, receipt["resume_note"]?.stringValue != nil, stopped[run] == nil { continue }
                let held = if case .array(let items)? = resume["held"] {
                    items.compactMap { if case .string(let id) = $0 { id } else { nil } }
                } else { [String]() }
                let question = if case .string(let text)? = resume["question"] { text } else { "" }
                stopped[run] = MyQueue.skillRunWords(skill: skill, run: run, question: question, held: held)
            }
        }
        for (run, words) in stopped.sorted(by: { $0.value < $1.value }) {
            do {
                var step = DeskStep(words: words, when: "own_turn", peers: steer.sources, elevated: steer.elevated,
                                    session: turn.verifiedSessionID, origin: origin,
                                    replyRoute: TurnEnvelope.current(turn: turn, surface: surface).persistedMetadata(),
                                    fileAccessCeiling: turn.fileAccessCeiling, turn: turn.id)
                step.run = turn.run
                step.ownWork = turn.ownWork
                try await MyQueue.addResume(step, run: run, store: store)
            } catch {
                nativeLog("[my-queue] a stopped skill run was not queued: \(error)")
            }
        }
    }

    nonisolated static func waitingOn(_ result: JSONValue) -> JSONValue? {
        if let need = InlineInteractionNeed.interaction(in: result), InlineInteractionNeed.blocksTurn(need) {
            return .object(["card": .string(need.id), "on": .string(need.title)])
        }
        guard ChatToolOutcome.isWaitingApproval(result), case .object(let fields) = result else { return nil }
        return .object(["card": fields["approvalId"] ?? fields["approval_id"] ?? .null, "on": .string("the user's approval of this call")])
    }

    @discardableResult func runToolDispatchRound(
        stem: TurnStem,
        providerCalls: [ParsedToolCall], invocationIDs: [String], holds: [String?],
        iterationRawText: String,
        thoughts: RoundThoughts = .init(),
        ctx: TurnContext,
        surface: String,
        sessionId: String?,
        arrivalSessionId: String?,
        tools: any ToolDispatchClient,
        progress: ToolProgress?,
        conversation: inout [LLMMessage],
        dispatches: inout [TurnEngineResult.ToolDispatchRecord],
        providerTools: ProviderToolNameMap,
        cancelFlagPath: URL? = nil,
        toolCallCodec: ToolCallCodec,
        markerCodec: TextMarkerCodec? = nil,
        toolBoundaryReason: LLMToolBoundaryReason? = nil,
        turn: Turn, work: ChatTurnWork
    ) async throws -> Set<String> {
        let prose = markerCodec?.throughLastMarker(iterationRawText)
            ?? ToolCallParser.stripToolUseMarkers(iterationRawText).trimmingCharacters(in: .whitespacesAndNewlines)
        let roundBase = dispatches.count
        let pairedIds = providerCalls.enumerated().map { idx, call in
            call.id.isEmpty
                ? "toolu_synth_\(roundBase + idx)_\(call.name)"
                : call.id
        }
        if toolCallCodec == .textMarkers, markerCodec == nil {
            var assistantBlocks = thoughts.message(prose)
            for (call, id) in zip(providerCalls, pairedIds) {
                let replay = try toolCallCodec.replayedCall(id: id, name: call.name, input: call.input)
                assistantBlocks.append(contentsOf: replay.content)
            }
            conversation.append(LLMMessage(role: .assistant, content: assistantBlocks))
        } else {
            conversation.append(try ToolCallCodec.assistantMessage(prose: prose, calls: providerCalls,
                pairedIDs: pairedIds, markerCodec: markerCodec, thoughts: thoughts))
        }

        if let assistant = conversation.last { work.imageRound?.include(assistant) }
        var active = turn
        active[CrossedMessage.Settled.self] = CrossedMessage.Settled()
        let carries = HeldSends.Carries(turn: &active)
        defer { carries.finish() }
        _ = AgentJobs.ReadWhole(turn: &active)
        let (toolResultBlocks, iterationRecords, expected) = try await dispatchIterationCalls(
            stem: stem,
            providerCalls: providerCalls, invocationIDs: invocationIDs, holds: holds,
            pairedIds: pairedIds,
            providerTools: providerTools,
            priorDispatches: dispatches,
            modelId: ctx.modelId,
            surface: surface,
            sessionId: sessionId,
            arrivalSessionId: arrivalSessionId,
            personaID: ctx.personaID,
            fluidContextTurn: ctx.fluidContextTurn,
            tools: tools,
            progress: progress,
            cancelFlagPath: cancelFlagPath,
            turn: active, work: work)
        dispatches.append(contentsOf: iterationRecords)
        conversation.append(contentsOf: LocalToolImage.continuation(toolResultBlocks))
        for block in toolResultBlocks {
            if case .toolResult(_, let content, _) = block, let result = try? JSONValue.parse(Data(content.utf8)) {
                ContactStory.take(result, turn: turn)
            }
        }
        if let toolBoundaryReason {
            TurnObservation.apply(.boundary(toolBoundaryReason), to: &conversation, surface: surface, turn: turn)
        }
        if StandingBotContinuity.isHelperTurn(turn: turn), iterationRecords.contains(where: { ChatToolOutcome.isWaitingApproval($0.result) }) {
            turn.execution?.waitForApproval()
        }
        if let waiting = iterationRecords.lazy
            .compactMap({ InlineInteractionNeed.interaction(in: $0.result) })
            .first(where: InlineInteractionNeed.blocksTurn) {
            turn.execution?.waitForInteraction(waiting)
        }
        return expected
    }

}
