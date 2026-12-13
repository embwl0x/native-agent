import Foundation
// Blueprint: | `CountsFace.swift` | `CountsFace`, `CountReading`, `InboxCountsFace`: finished attention, availability and status values for the Mac face |

public struct CountReading: FaceValue {
    public var value: Int?
    public var issue: String?
    public var isAvailable: Bool { value != nil && issue == nil }

    public init(value: Int? = nil, issue: String? = nil) {
        self.value = value
        self.issue = issue
    }
}

public struct InboxCountsFace: FaceValue {
    public var rows: [InboxItemRecord]
    public var noteIDs: [String]
    public var unread: CountReading
    public var isReading: Bool
    public var asking: PartFace.Row?

    public init(rows: [InboxItemRecord] = [], noteIDs: [String] = [], unread: CountReading = .init(), isReading: Bool = false,
                asking: PartFace.Row? = nil) {
        self.rows = rows
        self.noteIDs = noteIDs
        self.unread = unread
        self.isReading = isReading
        self.asking = asking
    }
}

public struct CountsFace: FaceValue {
    public var inbox = InboxCountsFace()
    public var approvals = ApprovalsFace()
    public var deskWaiting = CountReading()
    public var panels = PanelFreshnessFace()
    public var statuses = CountStatusValues()

    public init() {}
}
