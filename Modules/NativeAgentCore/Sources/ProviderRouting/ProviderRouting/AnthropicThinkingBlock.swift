// Blueprint: | `AnthropicThinkingBlock.swift` | Signed and redacted Anthropic thinking blocks for replay |

/// Exact provider thinking and signature, held together in memory; never rendered or persisted as conversation content.
struct AnthropicThinkingBlock: Sendable, Equatable {
    let type: String
    let text: String
    /// Keep the provider's signature paired with its thinking text.
    let signature: String?
    /// Redacted payloads must replay verbatim.
    let data: String?

    var wireBlock: [String: Any] {
        if type == "redacted_thinking" {
            return ["type": "redacted_thinking", "data": data ?? ""]
        }
        var block: [String: Any] = ["type": "thinking", "thinking": text]
        if let signature, !signature.isEmpty { block["signature"] = signature }
        return block
    }

    init?(responseBlock: [String: Any]) {
        guard let type = responseBlock["type"] as? String else { return nil }
        switch type {
        case "thinking":
            self.type = type
            self.text = responseBlock["thinking"] as? String ?? ""
            self.signature = responseBlock["signature"] as? String
            self.data = nil
        case "redacted_thinking":
            self.type = type
            self.text = ""
            self.signature = nil
            self.data = responseBlock["data"] as? String ?? ""
        default:
            return nil
        }
    }

    init(type: String, text: String, signature: String?, data: String?) {
        self.type = type
        self.text = text
        self.signature = signature
        self.data = data
    }
}
