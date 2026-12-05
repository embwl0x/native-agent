import DeskCore
// Blueprint: | `DeskQuickAction+Presentation.swift` | Pending wording for Desk actions |

public extension DeskQuickAction {
    var pendingLabel: String {
        switch self {
        case .close, .closeIfCurrent: return "Closing"
        case .setStatus: return "Updating status"
        case .note: return "Adding note"
        }
    }
}
