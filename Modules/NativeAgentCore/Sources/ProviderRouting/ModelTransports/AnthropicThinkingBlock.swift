// Blueprint: | `AnthropicThinkingBlock.swift` | Signed and redacted Anthropic thinking blocks for replay |

struct AnthropicThinkingBlock: Sendable, Equatable {
    private enum Payload: Sendable, Equatable {
        case thinking(text: String, signature: String?)
        case redacted(data: String)
    }

    private let payload: Payload

    var wireBlock: [String: Any] {
        switch payload {
        case .thinking(let text, let signature):
            var block: [String: Any] = ["type": "thinking", "thinking": text]
            if let signature, !signature.isEmpty { block["signature"] = signature }
            return block
        case .redacted(let data):
            return ["type": "redacted_thinking", "data": data]
        }
    }

    init?(type: String, text: String, signature: String?, data: String?) {
        switch type {
        case "thinking": payload = .thinking(text: text, signature: signature)
        case "redacted_thinking":
            guard let data, data.contains(where: { !$0.isWhitespace }) else { return nil }
            payload = .redacted(data: data)
        default: return nil
        }
    }
}
