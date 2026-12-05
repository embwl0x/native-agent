// Blueprint: | `KnowledgeGraphFace.swift` | Graph entities, relations and reading state |

public struct KnowledgeGraphFace: FaceValue {
    public var entities: [FaceGraphEntity]
    public var edges: [FaceGraphEdge]
    public var state: FaceReadState
    public init(entities: [FaceGraphEntity], edges: [FaceGraphEdge], state: FaceReadState) {
        self.entities = entities
        self.edges = edges
        self.state = state
    }
}
