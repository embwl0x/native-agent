// Blueprint: | `TranscriptReaderRules.swift` | Platform policy inputs for transcript readers |

public struct TranscriptReaderRules: Sendable {
    public var maxLagBytes: Int
    public var foldFollowsEnd: Bool
    public var copySkipsEmptyParagraphs: Bool

    public init(maxLagBytes: Int, foldFollowsEnd: Bool, copySkipsEmptyParagraphs: Bool) {
        self.maxLagBytes = maxLagBytes
        self.foldFollowsEnd = foldFollowsEnd
        self.copySkipsEmptyParagraphs = copySkipsEmptyParagraphs
    }
}
