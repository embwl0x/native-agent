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
        var iterAccumulated = ""
        var pendingProtocolDelta = ""
        private var lineHasProse = false
        var reasoningCharacters = 0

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
            guard case .textDelta(let delta) = event else { return "" }
            iterAccumulated += delta
            pendingProtocolDelta += delta
            let safe = codec.releasableProse(holding: &pendingProtocolDelta, lineHasProse: &lineHasProse)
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

    static func fitAndMeasure(_ messages: [LLMMessage], codec: ToolCallCodec, records: [ToolDispatchRecord],
                              context: TurnContext, system: String?, tools: [LLMToolSchema]?, window: Int,
                              root: URL, surface: String, session: String?, owner: String,
                              turn: Turn, call: LLMCall) async throws -> (conversation: [LLMMessage], wire: [LLMMessage], reasoningCharacters: Int) {
        let fixed = LLMMessage.inputCharacters([], system: system, tools: tools ?? [])
        @Sendable func reasoning(_ wire: [LLMMessage]) async throws -> Int {
            try await (turn.client as? ProviderLLMClient)?.reasoningCharacters(messages: wire, system: system, tools: tools,
                model: context.modelId, provider: context.providerId ?? call.admission?.provider, call: call) ?? 0
        }
        @Sendable func prepare(_ conversation: [LLMMessage]) throws -> TurnToolResultPointers.Candidate {
            let wire = try codec.providerMessages(conversation, records: records, schemas: context.toolSchemas, turn: turn)
            let base = try SessionContextRequest(messages: wire, systemAndToolsCharacters: fixed, historyCharacters: 0)
            return .init(wire: wire, base: base)
        }
        let (fitted, prepared, checks) = try await TurnToolResultPointers.fit(messages, window: window, dataRoot: root,
            surface: surface, sessionID: session, turn: turn, prepare: prepare) { candidate in
            let size = try await candidate.base.includingReasoning(reasoning(candidate.wire))
            return try await SessionContextMeasurement.measure(size, sessionId: owner, model: context.modelId,
                providerID: context.providerId, dataRoot: root, call: call)
        }
        let replay = try await reasoning(prepared.wire)
        try await SessionContextMeasurement.requireFits(prepared.base.includingReasoning(replay), sessionId: owner, model: context.modelId,
            providerID: context.providerId, dataRoot: root, windowTokens: window, call: call, pointerChecks: checks)
        return (fitted, prepared.wire, replay)
    }

    @discardableResult
    static func streamRound(llm: any LLMClient, messages: [LLMMessage], system: String?, model: String,
                            schemas: [LLMToolSchema], call: LLMCall, codec: ToolCallCodec, round: Stream,
                            stop: URL?, hearing: (arrivals: AsyncStream<ChatTurnSteering.Offer>,
                                                  onHearCut: (ChatTurnSteering.Offer) async throws -> Bool)? = nil,
                            isolation: isolated (any Actor)? = #isolation,
                            receive: (LLMMessageStreamEvent, String) async throws -> Void) async throws -> Bool {
        var requestCall = call
        requestCall[AdmittedReasoningCharacters.self] = round.reasoningCharacters
        if schemas.contains(where: { $0.name == "app" }) { AppToolExecutor.Hand.used() }
        let stream = llm.streamMessages(messages: messages, system: system, model: model, tools: codec.requestTools(schemas), call: requestCall)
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
        return false
    }
}
