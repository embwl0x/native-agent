// Blueprint: | `TranscriptReaderRules.swift` | Platform policy inputs for transcript readers, including how many lines a reader keeps drawn past the window (none given: the whole conversation) and how an answer's words come (none given: as they are written) |

public struct TranscriptReaderRules: Sendable {
    public var maxLagBytes: Int
    public var foldFollowsEnd: Bool
    public var copySkipsEmptyParagraphs: Bool
    public var reach: Int?
    public var arrival: TranscriptArrival?

    public init(maxLagBytes: Int, foldFollowsEnd: Bool, copySkipsEmptyParagraphs: Bool, reach: Int? = nil,
                arrival: TranscriptArrival? = nil) {
        self.maxLagBytes = maxLagBytes
        self.foldFollowsEnd = foldFollowsEnd
        self.copySkipsEmptyParagraphs = copySkipsEmptyParagraphs
        self.reach = reach
        self.arrival = arrival
    }
}
