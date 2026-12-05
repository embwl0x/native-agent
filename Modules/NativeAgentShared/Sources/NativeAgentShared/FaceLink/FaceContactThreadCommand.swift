// Blueprint: | `FaceContactThreadCommand.swift` | Contact thread action and target |

public enum FaceContactThreadCommand: Codable, Sendable, Equatable {
    case stop(contact: String, record: String)
    case resend(contact: String, item: String, session: String)

    public var label: String {
        switch self {
        case .stop: "Stop"
        case .resend: "Send again"
        }
    }
}
