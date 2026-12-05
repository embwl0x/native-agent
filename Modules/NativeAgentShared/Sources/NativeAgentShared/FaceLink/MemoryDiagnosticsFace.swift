// Blueprint: | `MemoryDiagnosticsFace.swift` | Memory diagnostic values and reading state |

public struct MemoryDiagnosticsFace: Sendable, Equatable {
    public var rows: [PartFace.Row]
    public var stale: Bool?
    public var embeddingIssue: WireFailure?
    public var state: FaceReadState
    public init(rows: [PartFace.Row], stale: Bool?, embeddingIssue: WireFailure?, state: FaceReadState) {
        self.rows = rows
        self.stale = stale
        self.embeddingIssue = embeddingIssue
        self.state = state
    }
}
