import NativeAgentCore
// Blueprint: | `LLMTransport.swift` | Checked provider transport contract: its connection opened ahead, its output allowance and its message stream |

public protocol LLMTransport: Sendable {
    var providerId: String { get }
    var requiresNetworkPath: Bool { get }
    func openConnection() async
    func requestOutputTokens(model: String, call: LLMCall) throws -> Int

    func streamMessages(
        messages: [LLMMessage],
        system: String?,
        model: String,
        tools: [LLMToolSchema]?,
        call: LLMCall
    ) -> AsyncThrowingStream<LLMMessageStreamEvent, Error>
}
