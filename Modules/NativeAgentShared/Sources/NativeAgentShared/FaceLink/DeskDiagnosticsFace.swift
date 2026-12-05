// Blueprint: | `DeskDiagnosticsFace.swift` | Desk diagnostic rows and reading state |

public struct DeskDiagnosticsFace: FaceValue {
    public var rows: [PartFace.Row]
    public var state: FaceReadState
    public init(rows: [PartFace.Row], state: FaceReadState) {
        self.rows = rows
        self.state = state
    }
}
