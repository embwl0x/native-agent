// Blueprint: | `OnboardingFace.swift` | Onboarding guidance and available steps |

public struct OnboardingFace: FaceValue {
    public var disposition: String
    public var agentName: String?
    public var abilityOverview: [PartFace.Row]
    public var state: FaceReadState
    public init(disposition: String, agentName: String?, abilityOverview: [PartFace.Row], state: FaceReadState) {
        self.disposition = disposition
        self.agentName = agentName
        self.abilityOverview = abilityOverview
        self.state = state
    }
}
