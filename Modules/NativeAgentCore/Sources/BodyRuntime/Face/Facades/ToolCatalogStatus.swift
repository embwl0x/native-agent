// Blueprint: | `ToolCatalogStatus.swift` | Tool availability and status words |

public enum ToolCatalogStatus: String, Sendable {
    case locked, unavailable, blocked, approval, active, available
    case unknown = "status unavailable"
    public enum Tone { case positive, neutral, warning, danger }
    public var title: String { rawValue }
    public var systemImage: String {
        switch self {
        case .locked: "lock"
        case .unavailable: "minus.circle"
        case .blocked: "hand.raised"
        case .approval: "checkmark.shield"
        case .active: "circle.fill"
        case .available: "checkmark.circle"
        case .unknown: "questionmark.circle"
        }
    }
    public var tone: Tone {
        switch self {
        case .active: .positive
        case .blocked: .danger
        case .locked, .approval, .unknown: .warning
        case .unavailable, .available: .neutral
        }
    }
}
