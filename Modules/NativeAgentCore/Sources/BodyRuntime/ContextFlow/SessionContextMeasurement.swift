import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import SenseCore
import MindCore
// Blueprint: | `SessionContextMeasurement.swift` | Measure context input and compare saved receipts |

public struct SessionContextMeasurement: Sendable {

    public let tokens: Int
    public let observedInputTokens: Int?
    public let outputTokens: Int
    public let requestCharacters: Int
    public let renderedCharacters: Int
    public let messageCount: Int
    public let charactersPerToken: Double
    public let source: String
    public let previousTurnTokens: Int?
    public let turnDeltaTokens: Int?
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
                               windowTokens: Int, call: LLMCall) async throws -> Self {
        let receipt = try LLMCallTraceRecorder.readSessionUsage(sessionId: sessionId, model: model, providerID: providerID, dataRoot: dataRoot)
        return try await read(rows: [], receipt: receipt, model: model, providerID: providerID,
            dataRoot: dataRoot, windowTokens: windowTokens, call: call, requestBuilder: { _, _, _ in request })
    }

    public static func requireFits(_ request: SessionContextRequest, sessionId: String,
                                   model: String, providerID: String?, dataRoot: URL,
                                   windowTokens: Int?, call: LLMCall) async throws {
        guard let windowTokens, windowTokens > 0 else {
            throw ProviderRoutingError.configurationFailed(
                "The selected model's context window is unavailable. Refresh its catalog in Providers before sending this request.")
        }
        let measurement = try await measure(request, sessionId: sessionId, model: model,
            providerID: providerID, dataRoot: dataRoot, windowTokens: windowTokens, call: call)
        let inputBudget = ContextBudgetPolicy.inputTokens(windowTokens: windowTokens, outputTokens: measurement.outputTokens)
        let physicalInputLimit = ContextBudgetPolicy.physicalInputTokens(windowTokens: windowTokens, outputTokens: measurement.outputTokens)
        let fits = measurement.tokens <= physicalInputLimit
        TurnTraceBus.fireFromContext(kind: "context.request.fit", sessionId: sessionId,
            surface: call.surface, payload: .object([
                "status": .string(fits ? "ready" : "refused"),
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

    private typealias Receipt = LLMCallTraceRecorder.SessionUsageReceipt

    public static func read(sessionId: String, model: String, providerID: String?,
                            dataRoot: URL, windowTokens: Int, call: LLMCall) async throws -> Self? {
        guard let receipt = try LLMCallTraceRecorder.readSessionUsage(sessionId: sessionId, model: model,
            providerID: providerID, dataRoot: dataRoot) else { return nil }
        let rows = try await readRows(sessionId: sessionId, dataRoot: dataRoot)
        return try await read(rows: rows, receipt: receipt, model: model,
                              providerID: providerID, dataRoot: dataRoot, windowTokens: windowTokens, call: call)
    }

    static func readRows(sessionId: String, dataRoot: URL) async throws -> [JSONValue] {
        let messages = try await SessionHistoryReader(dataRoot: dataRoot)
            .messagesWithStats(forSessionId: sessionId, strictEvidence: true).checkedMessages()
        return try messages.map { message in
            guard let row = message.extras, case .object = row else { throw CocoaError(.fileReadCorruptFile) }
            return row
        }
    }

    private static func read(rows: [JSONValue], receipt: Receipt?, model: String, providerID: String?,
                             dataRoot: URL, windowTokens: Int, call: LLMCall,
                             requestBuilder: SessionContextRequest.Builder? = nil) async throws -> Self {
        let ratio: Double
        let calibrated: Bool
        if let receipt, requestBuilder != nil || receipt.requestPlan != nil,
           receipt.lastRequestInputTokens > 0,
           let characters = receipt.requestCharacters, characters > 0 {
            ratio = Double(characters) / Double(receipt.lastRequestInputTokens)
            calibrated = true
        } else {
            ratio = ContextBudgetPolicy.transcriptCharactersPerToken
            calibrated = false
        }
        let characters: Int
        let historyCharacters: Int
        let source: String
        let output = try await outputAllowance(model: model, providerID: providerID, dataRoot: dataRoot, call: call)
        if let requestBuilder {
            let request = try await requestBuilder(rows, windowTokens, receipt?.requestPlan)
            characters = request.characters
            historyCharacters = request.historyCharacters
            source = calibrated ? "provider_calibrated_request" : "rendered_history_estimate"
        } else if calibrated, let data = receipt?.requestPlan {
            let plan = try JSONDecoder().decode(SessionContextPlan.self, from: data)
            guard plan.model.caseInsensitiveCompare(model) == .orderedSame, plan.provider == providerID else {
                throw ProviderRoutingError.configurationFailed("The provider receipt and its request builder disagree on the selected route.")
            }
            let request = try await plan.build(rows, dataRoot: dataRoot, heldWindow: receipt?.historyContextWindow,
                windowTokens: windowTokens, outputTokens: output, charactersPerToken: ratio)
            characters = request.characters
            historyCharacters = request.historyCharacters
            source = "provider_calibrated_request"
        } else {
            let history = try await rendered(rows, dataRoot: dataRoot, heldWindow: receipt?.historyContextWindow,
                windowTokens: windowTokens, outputTokens: output)
            characters = history
            historyCharacters = history
            source = "rendered_history_estimate"
        }
        let value = Double(characters) / ratio
        guard characters >= 0, historyCharacters >= 0,
              let tokens = Int(exactly: value.rounded(.up)), tokens >= 0 else {
            throw ProviderRoutingError.configurationFailed("The built request size is not representable; repair its context measurement.")
        }
        return Self(tokens: tokens, observedInputTokens: receipt?.lastRequestInputTokens,
            outputTokens: output, requestCharacters: characters, renderedCharacters: historyCharacters, messageCount: rows.count,
            charactersPerToken: ratio, source: source,
            previousTurnTokens: calibrated ? receipt?.previousTurnInputTokens : nil,
            turnDeltaTokens: calibrated ? receipt?.turnInputDeltaTokens : nil,
            previousHistoryContextWindow: receipt?.historyContextWindow)
    }

    private static func rendered(_ rows: [JSONValue], dataRoot: URL, heldWindow: String?, windowTokens: Int,
                                 outputTokens: Int) async throws -> Int {
        let messages = try rows.compactMap { row -> HistoryChatMessage? in
            guard case .object(let fields) = row,
                  case .string(let id)? = fields["id"], !id.isEmpty,
                  ContactThread.Line(fields).provenanceFailure == nil,
                  case .string(let role)? = fields["role"],
                  case .string(let content)? = fields["content"] else { throw CocoaError(.fileReadCorruptFile) }
            if fields["metadata"]?.objectValue?["awaitingConsumption"] == .bool(true) { return nil }
            let createdAt = try JSONRow(row).string("createdAt")
            return HistoryChatMessage(role: role, content: content, timestamp: createdAt, extras: row)
        }
        guard let admission = try await SessionHistoryMessages.admission(messages: messages, dataRoot: dataRoot, historyLimit: 1,
            budget: ContextBudgetPolicy.resolve(windowTokens: windowTokens)) else { return 0 }
        var projected = SessionHistoryMessages.project(admission)
        let tail = SessionHistoryTail(admission, rowCharacters: projected.rowCharacters)
        let anchor = tail.boundary(at: heldWindow) ?? 0
        if anchor > 0 { projected = tail.project(from: anchor) }
        let inputBudget = Double(ContextBudgetPolicy.inputTokens(windowTokens: windowTokens, outputTokens: outputTokens))
            * ContextBudgetPolicy.transcriptCharactersPerToken
        if Double(projected.characters) > inputBudget {
            let halfBudget = try SessionHistoryTail.halfBudgetCharacters(windowTokens: windowTokens, outputTokens: outputTokens,
                charactersPerToken: ContextBudgetPolicy.transcriptCharactersPerToken)
            for checkpoint in tail.fittingCheckpoints(halfBudgetCharacters: halfBudget,
                maximumRetainedCharacters: inputBudget, after: anchor) {
                projected = tail.project(after: checkpoint)
                if Double(projected.characters) <= inputBudget { break }
            }
        }
        return projected.characters
    }
}
