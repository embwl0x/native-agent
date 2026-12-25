// Blueprint: | `WorkPaneSnapshot.swift` | Work pane page and presentation state, with what an opened made piece says stands there |

public struct WorkPaneSnapshot: Codable, Sendable, Equatable {
    public enum Preferences {
        public static let openKey = "NativeAgent.workPane.open"
        public static let transientKey = "NativeAgent.workPane.transient"
        public static let widthKey = "NativeAgent.workPane.width"
        public static let selectionKey = "NativeAgent.workPane.selection"
        public static let sidebarsHiddenKey = "NativeAgent.shell.sidebarsHidden"
        public static let defaultWidth = 420.0
    }

    public var isVisible: Bool
    public var tab: String?
    public var reference: String?
    public var version: String?
    public var made: MadeSight?
    public init(isVisible: Bool, tab: String?, reference: String?, version: String? = nil) {
        self.isVisible = isVisible
        self.tab = tab
        self.reference = reference
        self.version = version
    }
}
