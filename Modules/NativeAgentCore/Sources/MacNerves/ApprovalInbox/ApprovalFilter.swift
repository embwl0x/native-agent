// Blueprint: | `ApprovalFilter.swift` | Approval status and action filter |

public struct ApprovalFilter: Sendable, Equatable {
    public var status: String?
    public var action: String?

    public init(status: String? = nil, action: String? = nil) {
        self.status = status
        self.action = action
    }

    public static let all = ApprovalFilter()
    public static let pending = ApprovalFilter(status: "pending")
    public static let resolved = ApprovalFilter(status: "resolved")
}
