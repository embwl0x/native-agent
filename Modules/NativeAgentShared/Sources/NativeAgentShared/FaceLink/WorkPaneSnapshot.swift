// Blueprint: | `WorkPaneSnapshot.swift` | Work pane page and presentation state |

public struct WorkPaneSnapshot: Codable, Sendable, Equatable {
    public var isVisible: Bool
    public var tab: String?
    public var reference: String?
    public var version: String?
    public init(isVisible: Bool, tab: String?, reference: String?, version: String? = nil) {
        self.isVisible = isVisible
        self.tab = tab
        self.reference = reference
        self.version = version
    }
}
