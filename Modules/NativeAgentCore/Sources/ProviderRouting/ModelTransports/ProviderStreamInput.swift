import NativeAgentCore
// Blueprint: | `ProviderStreamInput.swift` | Provider message request input and call context |

struct ProviderStreamInput: Sendable {
    let messages: [LLMMessage]
    let system: String?
    let model: String
    let tools: [LLMToolSchema]?
    let call: LLMCall
}
