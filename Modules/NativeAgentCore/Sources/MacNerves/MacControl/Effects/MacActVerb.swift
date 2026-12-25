// Blueprint: | `MacActVerb.swift` | Closed-loop Mac action verb vocabulary |

public enum MacActVerb: String, Sendable, Equatable, CaseIterable {
    case click
    case doubleClick = "double_click"
    case rightClick = "right_click"
    case hover
    case open
    case type
    case focus
    case select
    case toggle
    case dismiss
    case scroll
    case goToFolder = "go_to_folder"
}
