import Foundation
// Blueprint: | `PaletteFace.swift` | Global search ranks, destinations and readback |

public struct PaletteFace: FaceValue {
    public var view: UUID
    public var query: String
    public var ranks: [[PartFace.Row]]
    public var sourceFailures: [String: WireFailure]
    public var targets: [String: FacePaletteTarget]
    public var state: FaceReadState
    public init(view: UUID, query: String, ranks: [[PartFace.Row]], targets: [String: FacePaletteTarget],
                sourceFailures: [String: WireFailure], state: FaceReadState) {
        self.view = view
        self.query = query
        self.ranks = ranks
        self.sourceFailures = sourceFailures
        self.targets = targets
        self.state = state
    }
}
