// Blueprint: | `CodexCompletionTranscriptBinding.swift` | Durable delivery, request digest and model binding for a Codex completion |

public struct CodexCompletionTranscriptBinding: Sendable, Equatable, Codable {
    public let deliveryId: String
    public let requestDigest: String
    public let model: String
    public let reasoningEffort: String?

    public init(
        deliveryId: String,
        requestDigest: String,
        model: String,
        reasoningEffort: String?
    ) {
        self.deliveryId = deliveryId
        self.requestDigest = requestDigest
        self.model = model
        self.reasoningEffort = reasoningEffort
    }
}
