import NativeAgentCore
import PersistenceCore
// Blueprint: | `ChromePageText+Access.swift` | `ChromePageText.accessWall`; a sign-in, one-time code, challenge or consent page said as one |

extension ChromePageText {
    static func accessWall(_ page: [String: JSONValue]) -> (kind: String, sentence: String)? {
        guard case .object(let access)? = page["access"], let kind = access["kind"]?.stringValue else { return nil }
        let site = safe(access["site"]?.stringValue ?? "")
        let (what, needs): (String, String) = switch kind {
        case "sign_in": ("a sign-in page", "sign in")
        case "one_time_code": ("asking for a one-time code", "type the code")
        case "challenge": ("a check that the visitor is a person", "pass its check for a person")
        case "consent": ("a consent page", "choose what to allow")
        default: ("asking for access", "answer what it asks")
        }
        let tab = page["tabId"]?.nonnegativeInt64.map { "tab_id: \($0), " } ?? ""
        return (kind, "\(site) is showing \(what), not the page that was asked for; only the user can \(needs). "
            + "chrome.hand_over{\(tab)url: \"<the address asked for>\", needs: \"\(needs)\", then: \"<the errand's next step>\"} gives them this tab, "
            + "asks them once and brings the errand back by itself. If the tab is already closed, chrome.navigate opens the page again first.")
    }
}
