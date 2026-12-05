// Blueprint: | `SessionListFace.swift` | Conversation column rows and reading state |

/// Membership or order changes republish the list; row content that preserves both does not.
public struct SessionListFace: FaceValue {
    public var allIDs: [String] = []
    public var rows: [String] = []
    public var working: [String] = []
    public var briefs: [String] = []
    public var emptyIDs: [String] = []
    public var navigationIDs: [String] = []
    public var pinnedIDs: [String] = []
    public init() {}
}
