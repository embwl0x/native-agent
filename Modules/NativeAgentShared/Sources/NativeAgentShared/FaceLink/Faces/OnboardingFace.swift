// Blueprint: | `OnboardingFace.swift` | Onboarding guidance and available steps |

public enum OnboardingDisposition: String, Codable, Sendable {
    case resume, repairProfile, profileUnreadable, reset, alreadyOnboarded, blockedNeedsReset, fresh

    public enum ProfileState: Sendable, Equatable {
        case readable, missing, unreadable, notSetUp, undetermined
    }

    public var profileState: ProfileState {
        switch self {
        case .alreadyOnboarded: return .readable
        case .repairProfile: return .missing
        case .profileUnreadable: return .unreadable
        case .fresh: return .notSetUp
        case .resume, .reset, .blockedNeedsReset: return .undetermined
        }
    }

    public var requiresPresentation: Bool { self != .alreadyOnboarded }
}

public struct OnboardingFace: FaceValue {
    public static let arrivingItem = "arrival.progress"
    public var disposition: OnboardingDisposition
    public var agentName: String?
    public var abilityOverview: [PartFace.Row]
    public var copies: [PartFace.Row]
    public var state: FaceReadState
    public init(disposition: OnboardingDisposition, agentName: String?, abilityOverview: [PartFace.Row], copies: [PartFace.Row] = [],
                state: FaceReadState) {
        self.disposition = disposition
        self.agentName = agentName
        self.abilityOverview = abilityOverview
        self.copies = copies
        self.state = state
    }
}
