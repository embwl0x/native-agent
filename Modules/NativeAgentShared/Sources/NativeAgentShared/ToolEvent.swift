// Blueprint: | `ToolEvent.swift` | Tool invocation and result metadata for a transcript |

/// Tool evidence ordered by the Mac's monotonic sequence; older snapshots can omit activity.
public struct ToolEvent: Codable, Hashable, Sendable {
    public let name: String
    public let seq: Int
    public var activity: String?
    public var outcome: String?
    public var resultDetail: String?

    public init(name: String, seq: Int, activity: String? = nil, outcome: String? = nil, resultDetail: String? = nil) {
        self.name = name
        self.seq = seq
        self.activity = activity
        self.outcome = outcome
        self.resultDetail = resultDetail
    }
}
