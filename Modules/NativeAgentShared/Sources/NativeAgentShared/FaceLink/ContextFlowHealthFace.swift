// Blueprint: | `ContextFlowHealthFace.swift` | Context-flow health and its detail |

public struct ContextFlowHealthFace: FaceValue {
    public var health: FaceContextFlowHealth
    public var rows: [PartFace.Row]
    public var state: FaceReadState
    public init(health: FaceContextFlowHealth, rows: [PartFace.Row], state: FaceReadState) {
        self.health = health
        self.rows = rows
        self.state = state
    }
}
