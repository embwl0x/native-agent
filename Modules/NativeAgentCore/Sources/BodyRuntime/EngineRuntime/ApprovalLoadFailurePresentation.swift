// Blueprint: | `ApprovalLoadFailurePresentation.swift` | Explain a failed approval read with the retained row count |

/// Retained approvals are last-known, not evidence that the inbox is healthy.
public enum ApprovalLoadFailurePresentation {
    public static func banner(error: any Error, retainedApprovalCount: Int) -> String {
        let detail = UserFacingError.cause(error, action: "load approvals")
        let retained = retainedApprovalCount == 1
            ? "Approvals couldn't refresh — showing 1 previously loaded approval."
            : retainedApprovalCount > 1
                ? "Approvals couldn't refresh — showing \(retainedApprovalCount) previously loaded approvals."
                : "Approvals couldn't load."
        return "\(retained) \(detail)"
    }
}
