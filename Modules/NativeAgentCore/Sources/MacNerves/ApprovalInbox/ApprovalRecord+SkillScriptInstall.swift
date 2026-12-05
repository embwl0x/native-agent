// Blueprint: | `ApprovalRecord+SkillScriptInstall.swift` | Project whether an approval needs executable review |

extension ApprovalRecord {
    public var requiresExecutableReview: Bool {
        SwiftNativeApprovalInbox.requiresExecutableReview(action: action)
    }
}
