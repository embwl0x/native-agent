// Blueprint: | `SessionNavigationFace.swift` | Selected session and navigation readback |

/// Read availability has its own key, independent of the list's membership.
public struct SessionNavigationFace: FaceValue {
    public let hasLoadedIndex: Bool
    public let issue: String?
    public init(hasLoadedIndex: Bool, issue: String?) {
        self.hasLoadedIndex = hasLoadedIndex; self.issue = issue
    }
}
