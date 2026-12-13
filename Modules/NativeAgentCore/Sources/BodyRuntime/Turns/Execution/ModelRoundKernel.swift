import Foundation
import SenseCore
import NativeAgentCore
import ProviderRouting
import MindCore
// Blueprint: | `ModelRoundKernel.swift` | Shared request fitting, stream consumption and incremental prose release for resident and helper turns; a request carrying `app` marks the kept hand used |

enum ModelRoundKernel {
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

        func release(_ event: LLMMessageStreamEvent, codec: ToolCallCodec) -> String {
            guard case .textDelta(let delta) = event else { return "" }
            iterAccumulated += delta
            pendingProtocolDelta += delta
            return codec.releasableProse(holding: &pendingProtocolDelta, lineHasProse: &lineHasProse)
        }
    }

    static func fitAndMeasure(_ messages: [LLMMessage], codec: ToolCallCodec, records: [ToolDispatchRecord],
                              context: TurnContext, system: String?, tools: [LLMToolSchema]?, window: Int,
                              root: URL, surface: String, session: String?, owner: String,
                              turn: Turn, call: LLMCall) async throws -> (conversation: [LLMMessage], wire: [LLMMessage], reasoningCharacters: Int) {
        let fixed = LLMMessage.inputCharacters([], system: system, tools: tools ?? [])
        @Sendable func request(_ wire: [LLMMessage]) async throws -> (size: SessionContextRequest, replay: Int) {
            let replay = try await (turn.client as? ProviderLLMClient)?.reasoningCharacters(messages: wire, system: system, tools: tools,
                model: context.modelId, provider: context.providerId ?? call.admission?.provider, call: call) ?? 0
            let size = try SessionContextRequest(messages: wire, systemAndToolsCharacters: fixed + replay, historyCharacters: 0)
            return (size, replay)
        }
        let fitted = try await TurnToolResultPointers.fit(messages, window: window, dataRoot: root,
            surface: surface, sessionID: session, turn: turn) { candidate in
            let wire = try codec.providerMessages(candidate, records: records, schemas: context.toolSchemas, turn: turn)
            return try await SessionContextMeasurement.measure(request(wire).size, sessionId: owner, model: context.modelId,
                providerID: context.providerId, dataRoot: root, windowTokens: window, call: call)
        }
        let wire = try codec.providerMessages(fitted, records: records, schemas: context.toolSchemas, turn: turn)
        let admitted = try await request(wire)
        try await SessionContextMeasurement.requireFits(admitted.size, sessionId: owner, model: context.modelId,
            providerID: context.providerId, dataRoot: root, windowTokens: window, call: call)
        return (fitted, wire, admitted.replay)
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
