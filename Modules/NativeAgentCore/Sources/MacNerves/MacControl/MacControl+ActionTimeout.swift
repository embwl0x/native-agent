import Foundation
import PersistenceCore
// Blueprint: | `MacControl+ActionTimeout.swift` | Mac control action response budgets |

extension MacControl {
    public static func operationTimeoutSeconds(
        action: String,
        body: [String: JSONValue]
    ) -> Int {
        let action = action.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if case .int(let value) = body["timeout"] ?? .null {
            return max(1, min(Int(value), 120))
        }
        if case .double(let value) = body["timeout"] ?? .null,
           let timeout = Int(exactly: value.rounded(.towardZero)) {
            return max(1, min(timeout, 120))
        }
        switch action {
        case "keystroke", "click", "ax_act", "hand": return 15
        case "act": return 30
        case "clipboard_write": return 10
        case "menu_press": return 15
        case "shell": return 60
        default: return 90
        }
    }
}
