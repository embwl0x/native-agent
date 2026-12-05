import Foundation
import PersistenceCore
// Blueprint: | `SwiftNativeMacControl+ActionTimeout.swift` | Mac control action response budgets |

extension SwiftNativeMacControl {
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
        // Budget the effect wait plus the post-action AX walk, including any bounded renderer settle.
        case "act": return 30
        case "clipboard_write": return 10
        case "menu_press": return 15
        case "shell": return 60
        default: return 90
        }
    }
}
