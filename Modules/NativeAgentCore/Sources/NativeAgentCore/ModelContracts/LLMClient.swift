import Foundation
// Blueprint: | `LLMClient.swift` | Provider completion, streaming and measured routing contract |

public protocol LLMClient: Sendable {
    func complete(
        prompt: String,
        system: String?,
        model: String?,
        tools: [LLMToolSchema]?,
        call: LLMCall
    ) async throws -> String
    func streamMessages(
        messages: [LLMMessage],
        system: String?,
        model: String?,
        tools: [LLMToolSchema]?,
        call: LLMCall
    ) -> AsyncThrowingStream<LLMMessageStreamEvent, Error>

    func servingProviderID(model: String?, call: LLMCall) async throws -> String

    func requestOutputTokens(model: String, call: LLMCall) async throws -> Int

    func openConnection(call: LLMCall) async
}

extension LLMClient {
    public func openConnection(call: LLMCall) async {}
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
                    let flattened = llmCompatibilityPrompt(messages: messages) { role in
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
