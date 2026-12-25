import Foundation
// Blueprint: | `TranscriptArrival.swift` | How an answer's words come to a reader that gets them some at a time: how long until the next are due, and the frames a second they are laid at; the things placed among them wait for the words before them |

public struct TranscriptArrival: Sendable {
    public var due: ClosedRange<TimeInterval>
    public var frames: Float

    public init(due: ClosedRange<TimeInterval>, frames: Float) {
        self.due = due
        self.frames = frames
    }
}
