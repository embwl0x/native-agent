import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ChromeControlRuntimeError.swift` | Chrome relay startup, handshake and effect failures |

public enum ChromeControlRuntimeError: Error, LocalizedError, Sendable, Equatable {
    case disabled
    case paused(reason: String, remedy: JSONValue)
    case disconnected
    case stopped
    case connectionUnavailable(String)
    case handshakeRejected(String)
    case invalidResponse
    case requestTimedOut
    case extensionRejected(code: String, message: String)
    case readRanOut(String, stages: [String: JSONValue])
    case outcomeUnknown(action: String, reason: String, remedy: JSONValue? = nil)
    case socketFailure(Int32)
    case socketPathTooLong
    case relayUnavailable
    case unsafeSocketPath
    case conversationContext(String)

    var transportRemedy: JSONValue? {
        switch self {
        case .paused, .disconnected: remedy
        default: nil
        }
    }

    public var stages: [String: JSONValue] {
        if case .readRanOut(_, let stages) = self { return stages }
        return [:]
    }

    public var remedy: JSONValue? {
        switch self {
        case .disabled:
            return Repair.why(owner: "trust/policy.json / chromeControlPolicy.enabled",
                              tap: "NativeAgent > Trust > This Mac > Chrome control")
        case .paused(_, let remedy), .outcomeUnknown(_, _, .some(let remedy)): return remedy
        case .disconnected:
            let refusal = BrowserConnectionMirror.refusal()
            return Repair.remedy(owner: refusal.owner ?? "Chrome extension", nextCall: Repair.call(refusal.nextCall), tap: nil,
                instruction: refusal.instruction)
        case .stopped:
            return .object(["kind": .string("inspect"),
                "next_call": .object(["tool": .string("app"), "input": .object(["action": .string("chrome.status")])]),
                "instruction": .string("Read Chrome control's current connection status.")])
        default: return nil
        }
    }

    public var failureEffects: ToolFailureError.Effects? {
        switch self {
        case .outcomeUnknown: .unknown
        case .extensionRejected(let code, _) where ["invalid_url", "url_scheme_not_allowed", "navigation_url_blocked"].contains(code): .some(.none)
        case .disabled, .paused, .disconnected, .stopped,
             .connectionUnavailable, .handshakeRejected,
             .socketPathTooLong, .relayUnavailable, .unsafeSocketPath: .some(.none)
        case .invalidResponse, .requestTimedOut, .readRanOut, .extensionRejected, .socketFailure, .conversationContext: nil
        }
    }

    public var errorDescription: String? {
        switch self {
        case .disabled: return "Chrome control is off in Trust Center."
        case .paused(let reason, _): return "Pause everything is on. \(reason)"
        case .disconnected: return "I lost the connection to Chrome. No page was read."
        case .stopped: return "Chrome control has stopped."
        case .connectionUnavailable(let reason): return reason + " raw view · Chrome native messaging transport; no page was read."
        case .handshakeRejected(let reason): return "Chrome handshake rejected: \(reason)"
        case .invalidResponse: return "Chrome returned an invalid control response."
        case .requestTimedOut: return "Chrome did not answer before the control deadline."
        case .extensionRejected(let code, let message):
            let next: String = switch code {
            case "tab_not_owned": " chrome.navigate{url,new_tab:true} opens a new tab in the NativeAgent group."
            case "tab_strip_locked": " Ask the user to finish the drag or restart Chrome; do not repeat the call."
            case "tab_not_painted": " The tab was not activated; mac.look {app:\"Google Chrome\", pixels:true} shows the window as it is."
            case "snapshot_stale", "node_stale": " The page changed since that read; nothing was done. Read the page again and act on its new rows."
            default: ""
            }
            return "Chrome refused the control request (\(code)): \(message)" + next
        case .outcomeUnknown(let action, let reason, _):
            return """
                Chrome did not confirm \(action) after dispatch. \(reason) The action may have completed; do not automatically repeat it. Observe the page \
                before retrying.
                """
        case .socketFailure(let code): return "Chrome control socket failed (errno \(code))."
        case .socketPathTooLong: return "Chrome control socket path is too long."
        case .relayUnavailable: return "The bundled NativeAgent Chrome relay is unavailable."
        case .unsafeSocketPath: return "Chrome control refused to replace a non-socket filesystem entry."
        case .conversationContext(let message), .readRanOut(let message, _): return message

        }
    }
}
