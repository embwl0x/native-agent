// Blueprint: | `CognitionFace.swift` | Resident cognition controls and readback |

public struct CognitionFace: FaceValue {
    public var sections: [PartFace]
    public var proposals: [PartFace.Row]
    public var receipts: [PartFace.Row]
    public var organism: [PartFace.Row]
    public var capsule: [PartFace.Row]
    public var state: FaceReadState
    public init(sections: [PartFace], proposals: [PartFace.Row],
                receipts: [PartFace.Row], organism: [PartFace.Row], capsule: [PartFace.Row], state: FaceReadState) {
        self.sections = sections
        self.proposals = proposals
        self.receipts = receipts
        self.organism = organism
        self.capsule = capsule
        self.state = state
    }
}
