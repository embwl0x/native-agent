import NativeAgentCore
// Blueprint: | `ProviderStreamInput.swift` | Provider message request input and call context |

struct ProviderStreamInput: Sendable {
    var messages: [LLMMessage]
    let system: String?
    let model: String
    let tools: [LLMToolSchema]?
    let call: LLMCall
    var thoughtsRefused = false
}
