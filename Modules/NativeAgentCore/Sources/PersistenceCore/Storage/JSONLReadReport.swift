// Blueprint: | `JSONLReadReport.swift` | Report physical-line damage and JSONL selection coverage |

public struct JSONLReadReport: Sendable, Equatable {
    public var malformedLineCount: Int
    public var trailingPartialLine: Bool
    public var physicalLineCount: Int

    public init(
        malformedLineCount: Int = 0,
        trailingPartialLine: Bool = false,
        physicalLineCount: Int = 0
    ) {
        self.malformedLineCount = malformedLineCount
        self.trailingPartialLine = trailingPartialLine
        self.physicalLineCount = physicalLineCount
    }

    public var isClean: Bool { malformedLineCount == 0 && !trailingPartialLine }
}
