import Foundation
// Blueprint: | `AnthropicThinkingRecord.swift` | Anthropic thinking blocks bound to their originating request digest |

struct AnthropicThinkingRecord: Sendable {
    let blocks: [AnthropicThinkingBlock]
    let conversation: Data
}
