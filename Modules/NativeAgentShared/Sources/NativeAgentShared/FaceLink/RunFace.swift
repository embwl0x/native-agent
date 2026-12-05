// Blueprint: | `RunFace.swift` | Current run and published operation state |

public struct RunFace: FaceValue {
    public var id: String
    public var record: RunRecord?
    public var rows: [PartFace.Row]
    public var status: String?
    public var state: FaceReadState
    public init(id: String, record: RunRecord?, rows: [PartFace.Row], status: String?, state: FaceReadState) {
        self.id = id
        self.record = record
        self.rows = rows
        self.status = status
        self.state = state
    }
}
