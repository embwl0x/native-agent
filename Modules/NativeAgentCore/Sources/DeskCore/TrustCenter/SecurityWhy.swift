// Blueprint: | `SecurityWhy.swift` | The short code a Trust decision keeps for its reason, and the fixed sentence each code reads as; what the standing decides reads as the standing's own sentence |

public enum SecurityWhy: String, Codable, Sendable, Equatable {
    case standing, paused, unsigned, uncleared, unavailable, misnamed, stopped
    case peer, yours
    case yourTap = "your_tap", yourWord = "your_word", yourCard = "your_card", yourSend = "your_send", taskApproval = "task_approval"
    case ownUndo = "own_undo", ownCard = "own_card", forHelper = "for_helper", forAgent = "for_agent"
    case moreThanSend = "more_than_send", unproven, declined, unanswered

    public func sentence(standing: String?) -> String? {
        switch self {
        case .standing: standing
        case .paused: "Pause everything was on."
        case .unsigned: "It came from elsewhere with no verified signature."
        case .uncleared: "It came through a door you haven't cleared for this."
        case .unavailable: "I couldn't check what you allow, so nothing ran."
        case .misnamed: "It named something I can't do, so nothing ran."
        case .stopped: "It was stopped before it was decided."
        case .peer: "An agent you haven't trusted was steering me."
        case .yours: "What it does is yours to decide."
        case .yourTap: "You pressed it yourself."
        case .yourWord: "You asked for it in your own message."
        case .yourCard: "You approved it on its card."
        case .yourSend: "You sent it yourself."
        case .taskApproval: "You had approved the task it belongs to."
        case .ownUndo: "It undid something I had done."
        case .ownCard: "It puts its own card in front of you before it acts."
        case .forHelper: "Full Mac let me decide it for a helper."
        case .forAgent: "Full Mac let me decide it for another agent."
        case .moreThanSend: "It would also start something on this Mac, which a send doesn't cover."
        case .unproven: "I couldn't match it to the card it named, so it didn't run."
        case .declined: "You declined it."
        case .unanswered: "Its card ended without a yes from you."
        }
    }
}
