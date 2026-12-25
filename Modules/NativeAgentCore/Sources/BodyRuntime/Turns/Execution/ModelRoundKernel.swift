import Foundation
import SenseCore
import NativeAgentCore
import ProviderRouting
import MindCore
// Blueprint: | `ModelRoundKernel.swift` | Fit resident and helper rounds, stream prose and bound each unfinished call before dispatch |

enum ModelRoundKernel {
    struct DraftLimit: LocalizedError {
        static let bytes = 2 * AbilityStore.sourceLimit
        let received: Int
        var errorDescription: String? {
            "An unfinished tool call exceeded the inline limit again. No calls from that round ran. Earlier steps are preserved."
        }
    }

    class Stream {
        var warm: SessionRequestFit.Warm?
        var iterAccumulated = ""
        var pendingProtocolDelta = ""
        private var lineHasProse = false
        private var thoughts = RoundThoughts()
        var spokenThoughts: RoundThoughts {
            var spoken = thoughts
            spoken.spoken = iterAccumulated
            return spoken
        }

        func visiblePartial(_ codec: ToolCallCodec) -> String { codec.visiblePrefix(in: iterAccumulated) }

        func visibleTail(_ codec: ToolCallCodec) -> String {
            codec.visiblePrefix(in: pendingProtocolDelta, lineHasProse: lineHasProse)
        }

        func tailAtDispatch(_ codec: ToolCallCodec) -> String {
            codec.proseReleasedAtDispatch(pendingProtocolDelta, lineHasProse: lineHasProse)
        }

        private var nextMarkerCheck = DraftLimit.bytes

        func release(_ event: LLMMessageStreamEvent, codec: ToolCallCodec) throws -> String {
            if case .callInput(let input) = event, input.bytes > DraftLimit.bytes {
                throw DraftLimit(received: input.bytes)
            }
            thoughts.observe(event, said: iterAccumulated.utf8.count)
            guard case .textDelta(let delta) = event else { return "" }
            iterAccumulated += delta
            pendingProtocolDelta += delta
            let opening = pendingProtocolDelta.utf8.count == iterAccumulated.utf8.count
            let safe = opening && ToolCallParser.mayBecomeTextCall(pendingProtocolDelta)
                ? "" : codec.releasableProse(holding: &pendingProtocolDelta, lineHasProse: &lineHasProse)
            let held = pendingProtocolDelta.utf8.count
            if held > nextMarkerCheck {
                if let draft = ToolCallParser.callBeingWritten(in: pendingProtocolDelta), draft.input.utf8.count > DraftLimit.bytes {
                    throw DraftLimit(received: draft.input.utf8.count)
                }
                nextMarkerCheck = held + 1024
            } else if held <= DraftLimit.bytes { nextMarkerCheck = DraftLimit.bytes }
            return safe
        }
    }

    static func fitAndMeasure(_ pictures: TurnPictures, prepared: SessionRequestFit.Fitted?,
                              codec: ToolCallCodec, records: [ToolDispatchRecord],
                              context: TurnContext, system: String?, tools: [LLMToolSchema]?, window: Int,
                              root: URL, surface: String, session: String?, owner: String,
                              turn: Turn, call: LLMCall) async throws -> (pictures: TurnPictures, wire: [LLMMessage], size: SessionContextMeasurement) {
        let fixed = LLMMessage.inputCharacters([], system: system, tools: tools ?? [])
        @Sendable func prepare(_ conversation: [LLMMessage]) throws -> TurnToolResultPointers.Candidate {
            let wire: [LLMMessage]
            if let prepared, prepared.conversation == conversation { wire = prepared.wire }
            else { wire = try codec.providerMessages(conversation, records: records) }
            let base = try SessionContextRequest(messages: wire, systemAndToolsCharacters: fixed, historyCharacters: 0, model: context.modelId,
                settled: context.settledHistory)
            return .init(wire: wire, base: base)
        }
        let usage = try SessionRequestFit.usage(context.historyReplaySpec, sessionId: owner, model: context.modelId,
            provider: context.providerId, dataRoot: root)
        let fitted = try await TurnToolResultPointers.fit(pictures, records: records, window: window, dataRoot: root,
            surface: surface, sessionID: session, turn: turn, prepare: prepare) { candidate in
            try await SessionContextMeasurement.measure(candidate.base, usage: usage, model: context.modelId,
                providerID: context.providerId, dataRoot: root, call: call)
        }
        try fitted.size.requireFits(sessionId: owner, windowTokens: window, call: call, pointerChecks: fitted.checks)
        return (fitted.pictures, fitted.candidate.wire, fitted.size)
    }

    @discardableResult
    static func streamRound(llm: any LLMClient, messages: [LLMMessage], system: String?, model: String,
                            schemas: [LLMToolSchema], call: LLMCall, codec: ToolCallCodec, round: Stream,
                            stop: URL?, hearing: (arrivals: AsyncStream<ChatTurnSteering.Offer>,
                                                  onHearCut: (ChatTurnSteering.Offer) async throws -> Bool)? = nil,
                            isolation: isolated (any Actor)? = #isolation,
                            receive: (LLMMessageStreamEvent, String) async throws -> Void) async throws -> Bool {
        if schemas.contains(where: { $0.name == "app" }) { AppToolExecutor.Hand.used() }
        var call = call
        let cache = LLMCallTraceRecorder.Tally<LLMCallTraceRecorder.CachedPrefix?>(nil)
        call[LLMCallTraceRecorder.CachedPrefix.self] = cache
        let tools = codec.requestTools(schemas)
        let stream = llm.streamMessages(messages: messages, system: system, model: model, tools: tools, call: call)
        func checkStop() throws {
            try Task.checkCancellation()
            if let stop, ChatCancelFlag.isRaised(stop) { throw CancellationError() }
        }
        if let hearing {
            let merged = TurnRoundEvents(provider: stream, arrivals: hearing.arrivals)
            defer { merged.cancel() }
            for try await event in merged.stream {
                try checkStop()
                switch event {
                case .arrival(let offer):
                    if try await hearing.onHearCut(offer) {
                        try checkStop()
                        return true
                    }
                case .provider(let value): try await receive(value, round.release(value, codec: codec))
                }
            }
        } else {
            for try await event in stream {
                try checkStop()
                try await receive(event, round.release(event, codec: codec))
            }
        }
        try checkStop()
        if let receipt = cache.withLock({ $0 }), receipt.model == model, receipt.provider == call.admission?.provider {
            round.warm = SessionRequestFit.Warm(receipt: receipt, messages: messages, system: system, segments: call.systemSegments,
                tools: tools, scope: call.cacheScope)
        }
        return false
    }
}
