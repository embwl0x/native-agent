import Foundation
import PersistenceCore
// Blueprint: | `AutonomyGateError.swift` | Gate errors and refusal status mapping |

public enum AutonomyGateError: Error, LocalizedError, Equatable {
    case toolDenied(reason: String, remedy: JSONValue? = nil)
    case notRun(ToolNotRunStatus)
    case noApprovalInboxWired
    case approvalFilingFailed(String)
    case invalidApprovalTimeout

    public var notRunStatus: ToolNotRunStatus {
        switch self {
        case .toolDenied: return .blocked
        case .notRun(let status): return status
        case .noApprovalInboxWired: return .approvalUnavailable
        case .approvalFilingFailed: return .approvalFilingFailed
        case .invalidApprovalTimeout: return .approvalUnavailable
        }
    }

    public var errorDescription: String? {
        if case .invalidApprovalTimeout = self { return "Approval timeout must be finite, nonnegative and representable in nanoseconds; no request was filed." }
        if case .toolDenied(let reason, _) = self { return ToolNotRunStatus.blockedSentence(reason: reason) }
        return notRunStatus.sentence()
    }
}
