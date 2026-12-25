import Foundation
// Blueprint: | `TranscriptJoint.swift` | `TranscriptJoint`: a place in a shown conversation where rows are not here yet: the rows on either side of it, where the first missing one stands in the whole of it, how many are missing, and the day the words below it were said |

public struct TranscriptJoint: Equatable, Sendable {
    public var above: String?
    public var below: String
    public var start: Int
    public var rows: Int
    public var day: Date?

    public init(above: String?, below: String, start: Int, rows: Int, day: Date?) {
        (self.above, self.below, self.start, self.rows, self.day) = (above, below, start, rows, day)
    }
}
