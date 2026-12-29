import Foundation
import NativeAgentCore
// Blueprint: | `AnthropicMessagesWire.swift` | Anthropic Messages request and native or marker payload |

struct AnthropicMessagesWire: ProviderWireCodec {
    enum Payload: Sendable {
        case native
        case markers(substitutedFrom: String?, endsCalls: Bool)
    }

    let request: URLRequest
    let profile: any HTTPProviderProfile
    let model: String
    let call: LLMCall
    let payload: Payload
    let thread: ReasoningThread?
    let cacheMarkers: [LLMCacheMarker]
    var owner: String? = nil
}
