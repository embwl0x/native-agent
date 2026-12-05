import Foundation
import PersistenceCore
// Blueprint: | `ToolNotRunStatus.swift` | Tool refusal and approval outcomes projected into result status and detail |

/// Reporting only: these outcomes never grant permission or change admission.
public enum ToolNotRunStatus: String, Sendable, Equatable {
    case approvalFiled = "approval_filed"
    case approvalUnavailable = "approval_unavailable"
    case personDenied = "person_denied"
    case blocked
    case approvalCanceled = "approval_canceled"
    case approvalTimedOut = "approval_timed_out"
    case approvalFilingFailed = "approval_filing_failed"
    case approvalResolutionFailed = "approval_resolution_failed"
    case approvalDeliveryFailed = "approval_delivery_failed"

    public func sentence(location: String = "Mac chat or on your phone") -> String {
        switch self {
        case .approvalFiled: return "I haven’t run this; I filed an approval card you can use now in \(location)."
        case .approvalUnavailable: return """
            I haven’t run this or filed an approval card because I can’t request approval here; ask me in Mac chat, on your phone, or in Telegram \
            instead.
            """
        case .personDenied: return "I didn’t run this because you declined the approval request."
        case .blocked: return "I can’t run this because an access rule blocks it, and an approval cannot override that rule."
        case .approvalCanceled: return "I didn’t run this because the approval request was canceled."
        case .approvalTimedOut: return "I didn’t run this because the wait for approval ended without a decision."
        case .approvalFilingFailed: return "I didn’t run this because I couldn’t save an approval request."
        case .approvalResolutionFailed: return "I didn’t run this because I couldn’t confirm the approval decision."
        case .approvalDeliveryFailed: return "I haven’t run this; I saved an approval card in Mac chat or on your phone, but couldn’t send it to Telegram."
        }
    }

    public func reporting(_ value: JSONValue, location: String = "Mac chat or on your phone", tool: String? = nil) -> JSONValue {
        guard case .object(var fields) = value else { return value }
        fields["not_run_status"] = .string(rawValue)
        if fields["status"] == nil {
            fields["status"] = .string([.approvalFiled, .approvalDeliveryFailed].contains(self) ? "waiting_approval" : "not_run")
        }
        if self == .blocked {
            var named = tool
            if named == nil { named = fields["tool"]?.stringValue }
            fields["detail"] = .string(Self.blockedSentence(
                reason: fields["gate_reason"]?.stringValue ?? fields["detail"]?.stringValue ?? fields["message"]?.stringValue, tool: named))
        } else {
            fields["detail"] = .string(sentence(location: location))
        }
        if self == .approvalFiled, case .string(let id)? = fields["approvalId"] {
            fields["then"] = .string("app {action:\"queue.add\", args:{text:\"…\", when:\"after_card \(id)\"}} "
                + "keeps the step you will take once it is decided")
        }
        return .object(fields)
    }

    public static func blockedSentence(reason: String?, tool: String? = nil) -> String {
        let reason = reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if reason.isEmpty { return ToolNotRunStatus.blocked.sentence() }
        if reason.hasPrefix("autonomy=") || reason.hasPrefix("fileAccess=") {
            return "I can’t run \(tool ?? "this") — a rule in Settings blocks it."
        }
        return "Not run: \(reason)"
    }
}
