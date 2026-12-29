import Foundation
import NativeAgentCore
import MindCore
import MacNerves
import PersistenceCore
import DeskCore
import SenseCore
// Blueprint: | `AppToolExecutor+ChromeFollowed.swift` | `openChromeLink`, `chromeFollowed`, `chromeSeenAfter`, `chromeClickNote`; what followed a click or a key, and the page a link opens in another tab |

extension AppToolExecutor {
    func openChromeLink(_ obj: inout [String: JSONValue], surface: String, turn: Turn, run: ChromeRun) async -> [String: JSONValue]? {
        guard let url = obj["openIn"]?.stringValue else { return nil }
        let admission = await chromeFollowUpCheck("browser.chrome_navigate", surface: surface, turn: turn)
        if let stop = admission.stop { obj["open_note"] = .string(stop); return nil }
        do {
            let opened = try await run("browser.chrome_navigate", ["url": .string(url), "new_tab": .bool(true)])
            obj["opened_page"] = opened
            guard case .object(let page) = opened, page["outcome"] == .string("succeeded"), case .int? = page["tabId"] else {
                obj["open_note"] = .string(ChatToolOutcome.explanation(opened) ?? "The page it leads to was not seen opening.")
                return nil
            }
            obj["consequence"] = .string("opened_in_own_tab")
            return page
        } catch {
            obj["open_note"] = .string(error.localizedDescription)
            return nil
        }
    }

    static func chromeFollowed(_ obj: [String: JSONValue], snapshot: JSONValue?) -> [String: JSONValue] {
        guard let frame = snapshot?.objectValue, var receipt = obj["receipt"]?.objectValue,
              case .int(let tab)? = receipt["tabId"], frame["tabId"] == .int(tab),
              case .int(let sequence)? = receipt["userSequence"], frame["userSequence"] == .int(sequence),
              let later = frame["followed"]?.objectValue, let id = later["actionId"]?.nonblankString, receipt["id"] == .string(id) else { return obj }
        var result = obj
        if let opened = later["opened"] { result["opened"] = opened }
        guard ["none_seen", "target_gone", "navigation_started"].contains(obj["consequence"]?.stringValue ?? "none_seen"),
              let consequence = later["consequence"], consequence != .string("none_seen") else { return result }
        if consequence == .string("state_changed") || consequence == .string("dialog_opened") {
            guard obj["outcome"] == .string("succeeded"), later["verification"] == .string("verified"),
                  consequence == .string("state_changed") ? later["targetChange"]?.objectValue?.isEmpty == false : later["dialog"]?.stringValue != nil
            else { return result }
            if consequence == .string("state_changed") { result["targetChanged"] = .bool(true) }
        }
        for key in ["consequence", "dialog", "url", "documentId", "movedTo", "transitionQualifiers", "targetChange"] { result[key] = later[key] ?? result[key] }
        if obj["outcome"] == .string("succeeded"), let seen = later["verification"] {
            receipt["verification"] = seen
            result["verification"] = seen; result["receipt"] = .object(receipt)
        }
        return result
    }

    static func chromeSeenAfter(_ obj: [String: JSONValue]) -> String {
        guard obj["outcome"] == .string("outcome_unknown") else { return "" }
        let look = obj["look_for"]?.stringValue.map { " " + $0 } ?? ""
        if let url = (obj["url"] ?? obj["movedTo"])?.stringValue { return " Seen after it: the tab is at \(ChromePageText.safe(url))." + look }
        return (obj["consequence"] == .string("navigation_started") ? " Seen after it: Chrome began to open another page." : "") + look
    }

    static func chromeClickNote(_ verb: String, _ obj: [String: JSONValue]) -> String {
        let openedTabs = (obj["opened"]?.arrayValue ?? []).compactMap(\.objectValue).map { tab -> String in
            let title = String((tab["title"]?.stringValue ?? "").prefix(300)), url = String((tab["url"]?.stringValue ?? "").prefix(300))
            return (title.isEmpty || url.isEmpty ? title + url : title + " — " + url) + " (tab \(tab["tabId"]?.scalarText ?? "unknown"))"
        }
        let beside = openedTabs.isEmpty ? "" : " The page opened another tab: " + openedTabs.joined(separator: "; ") + ". It was left alone."
        return UntrustedText.neutralized(chromeConsequence(verb, obj) + beside)
    }

    private static func chromeConsequence(_ verb: String, _ obj: [String: JSONValue]) -> String {
        if obj["outcome"] == .string("outcome_unknown") {
            return "\(verb.lowercased()) unverified: its answer was lost, so whether it went through is unknown. Check before repeating it."
                + chromeSeenAfter(obj)
        }
        switch obj["consequence"]?.stringValue ?? "" {
        case "redirected":
            let redirects = obj["transitionQualifiers"]?.arrayValue?.compactMap(\.stringValue)
                .filter { $0 == "client_redirect" || $0 == "server_redirect" } ?? []
            return "\(verb) was followed by a redirect (\(redirects.joined(separator: ", ")))."
        case "form_sent": return "\(verb) sent the form, and Chrome opened the page that answered it."
        case "destination_reached": return "\(verb) opened the address the link named."
        case "other_destination": return "\(verb) was followed by a different address than the link named. Check the page before going on."
        case "navigated": return "Chrome opened another address after the \(verb.lowercased())."
        case "navigation_started": return "\(verb) was acknowledged and Chrome began to open another page."
        case "state_changed": return "\(verb) changed the target control."
        case "dialog_opened":
            let name = obj["dialog"]?.stringValue.map { $0.isEmpty ? "" : " \"\($0)\"" } ?? ""
            return "\(verb) opened a dialog\(name)."
        case "tab_opened": return "\(verb) was acknowledged."
        case "opened_in_own_tab":
            let page = obj["opened_page"]?.objectValue
            return "\(verb) followed a link that opens in another tab: \(page?["url"]?.stringValue ?? obj["openIn"]?.stringValue ?? "") is open in the "
                + "background as the agent's own tab\(page?["tabId"]?.scalarText.map { " \($0)" } ?? "")."
        case "opens_another_tab":
            return "\(verb) reached a link that opens \(obj["openIn"]?.stringValue ?? "a page") in another tab. "
                + (obj["open_note"]?.stringValue ?? "That tab was not opened; open the address to read it.")
        case "target_gone":
            return "\(verb.lowercased()) unverified: the page acknowledged it and the control is gone, which a redraw also does. Check before repeating it."
        default:
            return "\(verb) reached the control. Its effect is unconfirmed. Check the page before repeating it."
        }
    }
}
