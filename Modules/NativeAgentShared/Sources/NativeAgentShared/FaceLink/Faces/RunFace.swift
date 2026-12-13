// Blueprint: | `RunFace.swift` | Checked run record and read state |

public struct RunFace: FaceValue {
    public var id: String
    public var record: RunRecord?
    public var status: String? { record?.status }
    public var state: FaceReadState
    public init(id: String, record: RunRecord?, state: FaceReadState) {
        self.id = id
        self.record = record
        self.state = state
    }
}
