import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import SenseCore
import MindCore
// Blueprint: | `SessionContextMeasurement.swift` | Size the built request with the route's observed calibration and check its physical input limit |

public struct SessionContextMeasurement: Sendable {

    public let tokens: Int
    public let outputTokens: Int
    public let requestCharacters: Int
    public let renderedCharacters: Int
    public let charactersPerToken: Double
    public let source: String
    package let previousHistoryContextWindow: String?

    static func outputAllowance(model: String, providerID: String?, dataRoot: URL, call: LLMCall) async throws -> Int {
        guard let providerID, !providerID.isEmpty else {
            throw ProviderRoutingError.configurationFailed("The request's provider is unavailable; its output allowance cannot be measured.")
        }
        let client: any LLMClient
        if let turn = call.turn {
            guard let admitted = turn.client else {
                throw ProviderRoutingError.configurationFailed("The turn's admitted model client is unavailable; its output allowance cannot be measured.")
            }
            client = admitted
        } else {
            client = makeResidentProviderLLMClient(dataRoot: dataRoot)
        }
        var sizingTurn = call.turn ?? Turn(dataRoot: dataRoot).with(\.envelope, TurnEnvelope.native("context_measurement", surface: call.surface))
        sizingTurn.admission = ModelAdmission(provider: providerID, model: model,
            reasoningEffort: call.admission?.reasoningEffort, serviceTier: call.admission?.serviceTier)
        var sizingCall = call
        sizingCall.turn = sizingTurn
        let output = try await client.requestOutputTokens(model: model, call: sizingCall)
        guard output >= 0 else {
            throw ProviderRoutingError.configurationFailed("The request adapter reported an invalid output allowance.")
        }
        return output
    }

    public static func measure(_ request: SessionContextRequest, sessionId: String,
                               model: String, providerID: String?, dataRoot: URL,
                               call: LLMCall) async throws -> Self {
        let receipt = try LLMCallTraceRecorder.readSessionUsage(sessionId: sessionId, model: model, providerID: providerID, dataRoot: dataRoot)
        let ratio: Double
        let source: String
        if let receipt, receipt.lastRequestInputTokens > 0, let characters = receipt.requestCharacters, characters > 0 {
            ratio = Double(characters) / Double(receipt.lastRequestInputTokens)
            source = "provider_calibrated_request"
        } else {
            ratio = ContextBudgetPolicy.transcriptCharactersPerToken
            source = "rendered_history_estimate"
        }
        let output = try await outputAllowance(model: model, providerID: providerID, dataRoot: dataRoot, call: call)
        let value = Double(request.characters) / ratio
        guard request.characters >= 0, request.historyCharacters >= 0,
              let tokens = Int(exactly: value.rounded(.up)), tokens >= 0 else {
            throw ProviderRoutingError.configurationFailed("The built request size is not representable; repair its context measurement.")
        }
        return Self(tokens: tokens, outputTokens: output, requestCharacters: request.characters,
            renderedCharacters: request.historyCharacters, charactersPerToken: ratio, source: source,
            previousHistoryContextWindow: receipt?.historyContextWindow)
    }

    public static func requireFits(_ request: SessionContextRequest, sessionId: String,
                                   model: String, providerID: String?, dataRoot: URL,
                                   windowTokens: Int?, call: LLMCall, pointerChecks: Int = 0) async throws {
        guard let windowTokens, windowTokens > 0 else {
            throw ProviderRoutingError.configurationFailed(
                "The selected model's context window is unavailable. Refresh its catalog in Providers before sending this request.")
        }
        let measurement = try await measure(request, sessionId: sessionId, model: model,
            providerID: providerID, dataRoot: dataRoot, call: call)
        let inputBudget = ContextBudgetPolicy.inputTokens(windowTokens: windowTokens, outputTokens: measurement.outputTokens)
        let physicalInputLimit = ContextBudgetPolicy.physicalInputTokens(windowTokens: windowTokens, outputTokens: measurement.outputTokens)
        let fits = measurement.tokens <= physicalInputLimit
        TurnTraceBus.fireFromContext(kind: "context.request.fit", sessionId: sessionId,
            surface: call.surface, payload: .object([
                "status": .string(fits ? "ready" : "refused"),
                "pointerChecks": .int(Int64(pointerChecks)),
                "inputTokens": .int(Int64(measurement.tokens)),
                "outputTokens": .int(Int64(measurement.outputTokens)),
                "windowTokens": .int(Int64(windowTokens)),
                "inputBudgetTokens": .int(Int64(inputBudget)),
                "physicalInputLimitTokens": .int(Int64(physicalInputLimit)),
                "requestCharacters": .int(Int64(request.characters)),
                "source": .string(measurement.source)
            ]), turn: call.turn)
        guard fits else {
            throw ToolFailureError(
                """
                    The built request still exceeds its physical input limit after fitting (\(measurement.tokens) measured input; \
                    \(physicalInputLimit) available, \(measurement.outputTokens) output allowance; \(windowTokens) model window). This request was not sent. Reduce the \
                    current input or inspect its retained tool results before continuing.
                    """,
                effects: .none, owner: "chat/messages/\(sessionId).jsonl", code: "context_window_exceeded", status: .refused, recovery: .repair)
        }
    }
}
