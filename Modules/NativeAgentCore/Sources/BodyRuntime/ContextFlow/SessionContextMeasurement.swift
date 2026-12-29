import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import SenseCore
import MindCore
// Blueprint: | `SessionContextMeasurement.swift` | `SessionContextMeasurement`: the built request's text at the density the route last observed and its pictures at what they cost by size, checked against the physical input limit |

public struct SessionContextMeasurement: Sendable {

    public let tokens: Int
    public let outputTokens: Int
    public let requestCharacters: Int
    public let pictureTokens: Int
    public let renderedCharacters: Int
    public let charactersPerToken: Double
    public let source: String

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

    package static func measure(_ request: SessionContextRequest, usage: LLMCallTraceRecorder.RouteUsage,
                                model: String, providerID: String?, dataRoot: URL,
                                call: LLMCall) async throws -> Self {
        let observed = usage.density?.charactersPerToken
        let ratio = observed ?? ContextBudgetPolicy.transcriptCharactersPerToken
        let source = observed == nil ? "rendered_history_estimate" : "provider_calibrated_request"
        let output = try await outputAllowance(model: model, providerID: providerID, dataRoot: dataRoot, call: call)
        let value = Double(request.characters) / ratio
        guard request.characters >= 0, request.historyCharacters >= 0,
              let textTokens = Int(exactly: value.rounded(.up)), textTokens >= 0,
              case let (tokens, overflow) = textTokens.addingReportingOverflow(request.pictureTokens), !overflow else {
            throw ProviderRoutingError.configurationFailed("The built request size is not representable; repair its context measurement.")
        }
        return Self(tokens: tokens, outputTokens: output, requestCharacters: request.characters,
            pictureTokens: request.pictureTokens, renderedCharacters: request.historyCharacters, charactersPerToken: ratio, source: source)
    }

    func requireFits(sessionId: String, windowTokens: Int?, call: LLMCall, pointerChecks: Int = 0) throws {
        guard let windowTokens, windowTokens > 0 else {
            throw ProviderRoutingError.configurationFailed(
                "The selected model's context window is unavailable. Refresh its catalog in Providers before sending this request.")
        }
        let inputBudget = ContextBudgetPolicy.inputTokens(windowTokens: windowTokens, outputTokens: outputTokens)
        let physicalInputLimit = ContextBudgetPolicy.physicalInputTokens(windowTokens: windowTokens, outputTokens: outputTokens)
        let fits = tokens <= physicalInputLimit
        TurnTraceBus.fireFromContext(kind: "context.request.fit", sessionId: sessionId,
            surface: call.surface, payload: .object([
                "status": .string(fits ? "ready" : "refused"),
                "pointerChecks": .int(Int64(pointerChecks)),
                "inputTokens": .int(Int64(tokens)),
                "outputTokens": .int(Int64(outputTokens)),
                "windowTokens": .int(Int64(windowTokens)),
                "inputBudgetTokens": .int(Int64(inputBudget)),
                "physicalInputLimitTokens": .int(Int64(physicalInputLimit)),
                "requestCharacters": .int(Int64(requestCharacters)),
                "pictureTokens": .int(Int64(pictureTokens)),
                "source": .string(source)
            ]), turn: call.turn)
        guard fits else {
            throw ToolFailureError("I didn’t send this request. " + ProviderFailure.contextTooLong.localizedDescription,
                effects: .none, owner: DataRootPaths.transcriptSource(sessionId), code: "context_window_exceeded", status: .refused,
                instruction: "Measured \(tokens) input tokens, \(physicalInputLimit) available after reserving \(outputTokens) of \(windowTokens) for output.",
                recovery: .repair)
        }
    }
}
