// Blueprint: | `AgentScreenFace.swift` | Agent screen selection, available rooms and reading state |

public struct AgentScreenFace: FaceValue {
    public var room: String
    public var scope: String?
    public var text: String?
    public var state: FaceReadState
    public init(room: String, scope: String?, text: String?, state: FaceReadState) {
        self.room = room
        self.scope = scope
        self.text = text
        self.state = state
    }
}
