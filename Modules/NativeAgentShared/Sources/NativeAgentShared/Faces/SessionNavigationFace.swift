// Blueprint: | `SessionNavigationFace.swift` | Session index readiness and navigation issue readback |

public struct SessionNavigationFace: FaceValue {
    public let hasLoadedIndex: Bool
    public let issue: String?
    public init(hasLoadedIndex: Bool, issue: String?) {
        self.hasLoadedIndex = hasLoadedIndex; self.issue = issue
    }
}
