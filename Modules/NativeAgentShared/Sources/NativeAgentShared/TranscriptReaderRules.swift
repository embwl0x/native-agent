// Blueprint: | `TranscriptReaderRules.swift` | Platform policy inputs for transcript readers |

public struct TranscriptReaderRules: Sendable {
    public var maxLagBytes: Int
    public var layoutAboveOnlyWhenBlocksChange: Bool
    public var foldFollowsEnd: Bool
    public var copySkipsEmptyParagraphs: Bool

    public init(maxLagBytes: Int, layoutAboveOnlyWhenBlocksChange: Bool, foldFollowsEnd: Bool, copySkipsEmptyParagraphs: Bool) {
        self.maxLagBytes = maxLagBytes
        self.layoutAboveOnlyWhenBlocksChange = layoutAboveOnlyWhenBlocksChange
        self.foldFollowsEnd = foldFollowsEnd
        self.copySkipsEmptyParagraphs = copySkipsEmptyParagraphs
    }
}
