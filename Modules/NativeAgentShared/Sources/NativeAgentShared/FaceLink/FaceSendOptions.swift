// Blueprint: | `FaceSendOptions.swift` | Chat send presentation and turn options |

public struct FaceSendOptions: Codable, Sendable, Equatable {
    public var hideUserBubble: Bool
    public var choice: ProviderTurnChoice?
    public var continuationReference: String?
    public init(hideUserBubble: Bool, choice: ProviderTurnChoice?, continuationReference: String?) {
        self.hideUserBubble = hideUserBubble
        self.choice = choice
        self.continuationReference = continuationReference
    }
}
