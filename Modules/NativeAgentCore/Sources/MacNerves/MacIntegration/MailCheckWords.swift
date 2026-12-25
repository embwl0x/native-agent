import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MailCheckWords.swift` | What one Mail read established about reaching Mail, in words and with the next step |

public enum MailCheckWords {
    public static func readiness(from result: JSONValue) -> (status: String, word: String, next: String?) {
        let out = result.objectValue ?? [:]
        func text(_ key: String) -> String? { out[key]?.nonemptyString }
        switch text("status") {
        case "completed" where text("account_coverage") == "complete":
            return ("ready", "Ready", nil)
        case "partial" where text("account_coverage") == "partial":
            if out["accounts_not_listed"]?.arrayValue?.isEmpty == false, let message = text("message") {
                return ("ready", "Some accounts missing", message + " Check those accounts in Apple Mail, then choose Check Mail.")
            }
        case "denied":
            return ("needs_permission", "Needs macOS permission",
                    "Allow NativeAgent to control Mail in System Settings → Privacy & Security → Automation.")
        case "failed" where text("reason") == "mailbox_coverage_unavailable":
            return ("unavailable", "Mailboxes unavailable", text("message"))
        case "failed" where text("reason") == "not_configured":
            return ("needs_setup", "Needs setup", text("fix"))
        case "failed":
            return ("failed", "Check failed", text("error") ?? text("reason").map { "Mail said: \($0.replacingOccurrences(of: "_", with: " "))." })
        default: break
        }
        return ("unavailable", "Accounts unconfirmed", "I couldn’t verify which accounts I can read. Open Apple Mail, then choose Check Mail.")
    }
}
