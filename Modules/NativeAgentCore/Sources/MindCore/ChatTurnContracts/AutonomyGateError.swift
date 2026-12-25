import Foundation
import PersistenceCore
// Blueprint: | `AutonomyGateError.swift` | Gate errors and refusal status mapping |

public enum AutonomyGateError: Error, LocalizedError, Equatable {
    case toolDenied(reason: String, remedy: JSONValue? = nil)
    case notRun(ToolNotRunStatus)
    case approvalFilingFailed(String)

    public var notRunStatus: ToolNotRunStatus {
        switch self {
        case .toolDenied: return .blocked
        case .notRun(let status): return status
        case .approvalFilingFailed: return .approvalFilingFailed
        }
    }

    public var errorDescription: String? {
        if case .toolDenied(let reason, _) = self { return ToolNotRunStatus.blockedSentence(reason: reason) }
        return notRunStatus.sentence()
    }
}
