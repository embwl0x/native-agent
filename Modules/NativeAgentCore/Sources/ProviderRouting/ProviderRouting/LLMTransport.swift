import NativeAgentCore
// Blueprint: | `LLMTransport.swift` | Checked provider transport request and message-stream contract |

public protocol LLMTransport: Sendable {
    var providerId: String { get }
    /// Exact wire output cap; zero explicitly declares no output-cap field. A transport that writes a cap takes it, while a run's budget is bound,
    /// from `FirstPartyExecutionControls.budgetedOutputTokens`: min(remaining budget, effective ceiling).
    func requestOutputTokens(model: String, call: LLMCall) throws -> Int

    func streamMessages(
        messages: [LLMMessage],
        system: String?,
        model: String,
        tools: [LLMToolSchema]?,
        call: LLMCall
    ) -> AsyncThrowingStream<LLMMessageStreamEvent, Error>
}
