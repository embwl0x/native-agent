import Foundation
// Blueprint: | `AnthropicThinkingRecord.swift` | Anthropic thinking blocks bound to their originating request digest |

/// Thinking with the digest of the request that produced it: model, system, tools and every message. The provider accepts it back only in that conversation.
struct AnthropicThinkingRecord: Sendable {
    let blocks: [AnthropicThinkingBlock]
    let conversation: Data
}
