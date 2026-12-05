import Foundation
// Blueprint: | `LLMClient.swift` | Provider completion, streaming and measured routing contract |

// Keep the shared LLM boundary below its callers so they do not acquire a dependency on DreamREMCycle.
public protocol LLMClient: Sendable {
    /// Named completion retains the calling route, purpose and optional tool offer. Nil or empty tools preserve the existing no-tools wire request.
    func complete(
        prompt: String,
        system: String?,
        model: String?,
        tools: [LLMToolSchema]?,
        call: LLMCall
    ) async throws -> String
    /// Structured streaming variant for tool-capable chat surfaces. Providers with native structured SSE support yield text deltas and tool-call events as they
    /// arrive; complete-only clients flatten messages into the named completion and emit the completed text as one delta.
    func streamMessages(
        messages: [LLMMessage],
        system: String?,
        model: String?,
        tools: [LLMToolSchema]?,
        call: LLMCall
    ) -> AsyncThrowingStream<LLMMessageStreamEvent, Error>

    /// The provider a `streamMessages` call for `model` would be served by right now for `call` — the same
    /// resolution the call runs, so a caller choosing how to talk to the adapter reads its checked answer instead of guessing from a model prefix. Unavailable
    /// routing preserves the owner's error before a grammar is chosen.
    func servingProviderID(model: String?, call: LLMCall) async throws -> String

    /// The output cap this request's adapter will put on the wire. Zero means that transport sends no output-cap field, not an unknown model limit.
    func requestOutputTokens(model: String, call: LLMCall) async throws -> Int
}

extension LLMClient {
    public func requestOutputTokens(model: String, call: LLMCall) async throws -> Int {
        throw LLMErrorForOutputMeasurement.unavailable
    }
    public func servingProviderID(model: String?, call: LLMCall) async throws -> String {
        throw LLMErrorForOutputMeasurement.providerUnavailable
    }
}

private enum LLMErrorForOutputMeasurement: LocalizedError {
    case unavailable, providerUnavailable
    var errorDescription: String? {
        switch self {
        case .unavailable: "This model client does not expose its request output allowance; context admission is unavailable."
        case .providerUnavailable: "This model client does not expose its serving provider; tool protocol admission is unavailable."
        }
    }
}

extension LLMClient {
    public func streamMessages(
        messages: [LLMMessage],
        system: String?,
        model: String?,
        tools: [LLMToolSchema]?,
        call: LLMCall
    ) -> AsyncThrowingStream<LLMMessageStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let flattened = try llmCompatibilityPrompt(messages: messages) { role in
                        switch role {
                        case .user: "USER:"
                        case .assistant: "ASSISTANT:"
                        case .system: "SYSTEM:"
                        }
                    }
                    let reply = try await complete(prompt: flattened.text, system: system, model: model,
                        tools: tools, call: call)
                    if !reply.isEmpty {
                        continuation.yield(.textDelta(reply))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
