import NativeAgentCore
// Blueprint: | `LLMTransport.swift` | Checked provider transport request and message-stream contract |

public protocol LLMTransport: Sendable {
    var providerId: String { get }
    func requestOutputTokens(model: String, call: LLMCall) throws -> Int

    func streamMessages(
        messages: [LLMMessage],
        system: String?,
        model: String,
        tools: [LLMToolSchema]?,
        call: LLMCall
    ) -> AsyncThrowingStream<LLMMessageStreamEvent, Error>
}
