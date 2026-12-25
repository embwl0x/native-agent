import Foundation
// Blueprint: | `LLMReasoning.swift` | A model's own thought: one opaque provider item, the route and model it came from, and the digest of what was sent before it |

public struct LLMReasoning: Sendable, Equatable {
    public let provider: String
    public let model: String
    public let item: Data
    public let prefix: Data?

    public init(provider: String, model: String, item: Data, prefix: Data? = nil) {
        self.provider = provider
        self.model = model
        self.item = item
        self.prefix = prefix
    }
}

extension LLMMessage {
    public var reasoningCount: Int {
        content.reduce(0) { if case .reasoning = $1 { $0 + 1 } else { $0 } }
    }

    public var withoutReasoning: LLMMessage {
        reasoningCount == 0 ? self : LLMMessage(role: role, content: content.filter {
            if case .reasoning = $0 { false } else { true }
        })
    }
}
