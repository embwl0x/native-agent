// Blueprint: | `BotRunStatus.swift` | Standing helper execution and approval states. |

public enum BotRunStatus: String, Codable, Sendable {
    case completed, stopped, interrupted, failed
    case waitingForApproval = "waiting for approval"
    case waitingOnPerson = "waiting on you"
}
