// Blueprint: | `ChatChoiceWrite.swift` | Submitted composer provider choice |

public struct ChatChoiceWrite: Codable, Sendable, Equatable {
    public var choice: ProviderTurnChoice
    public var expectedBaseline: ProviderTurnChoice?
    public var expectedRevision: Double
    public var edit: ChatChoiceEdit
    public init(choice: ProviderTurnChoice, expectedBaseline: ProviderTurnChoice?, expectedRevision: Double, edit: ChatChoiceEdit = .selection) {
        self.choice = choice
        self.expectedBaseline = expectedBaseline
        self.expectedRevision = expectedRevision
        self.edit = edit
    }
}
