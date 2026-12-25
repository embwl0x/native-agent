// Blueprint: | `FaceSendOptions.swift` | Chat send bubble presentation and option validation |

public struct FaceSendOptions: Codable, Sendable, Equatable {
    public var hideUserBubble: Bool
    private var choice: ProviderTurnChoice?
    private var continuationReference: String?

    public var hasUnsupportedOptions: Bool { choice != nil || continuationReference != nil }

    public init(hideUserBubble: Bool) {
        self.hideUserBubble = hideUserBubble
    }
}
