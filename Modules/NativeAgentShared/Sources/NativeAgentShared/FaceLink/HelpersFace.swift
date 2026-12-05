// Blueprint: | `HelpersFace.swift` | Helper inventory and reading state |

public struct HelpersFace: FaceValue {
    public var rows: [PartFace.Row]
    public var runningIDs: [String]
    public var waitingIDs: [String]
    public var needsYouIDs: [String]
    public var state: FaceReadState
    public init(rows: [PartFace.Row], runningIDs: [String], waitingIDs: [String], needsYouIDs: [String], state: FaceReadState) {
        self.rows = rows
        self.runningIDs = runningIDs
        self.waitingIDs = waitingIDs
        self.needsYouIDs = needsYouIDs
        self.state = state
    }
}
