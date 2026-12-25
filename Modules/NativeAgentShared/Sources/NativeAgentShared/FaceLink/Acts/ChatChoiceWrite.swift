// Blueprint: | `ChatChoiceWrite.swift` | Submitted composer provider choice |

public struct ChatChoiceWrite: Codable, Sendable, Equatable {
    public var choice: ProviderTurnChoice
    public var expectedBaseline: ProviderTurnChoice?
    public var expectedRevision: Double
    public var edit: ChatChoiceEdit
    public var matchesEdit: Bool {
        guard let baseline = expectedBaseline else { return edit == .selection }
        let sameModel = baseline.provider == choice.provider && baseline.model == choice.model
        let sameEffort = baseline.reasoningEffort == choice.reasoningEffort
        let sameSpeed = baseline.fast == choice.fast
        switch edit {
        case .selection: return sameEffort && sameSpeed
        case .reasoning: return sameModel && sameSpeed
        case .fast: return sameModel && sameEffort
        }
    }

    public init(choice: ProviderTurnChoice, expectedBaseline: ProviderTurnChoice?, expectedRevision: Double, edit: ChatChoiceEdit = .selection) {
        self.choice = choice
        self.expectedBaseline = expectedBaseline
        self.expectedRevision = expectedRevision
        self.edit = edit
    }
}
