// Blueprint: | `HelperRunsFace.swift` | Helper run results and reading state |

public struct HelperRunsFace: FaceValue {
    public var helper: String
    public var runs: [PartFace.Row]
    public var state: FaceReadState
    public init(helper: String, runs: [PartFace.Row], state: FaceReadState) {
        self.helper = helper
        self.runs = runs
        self.state = state
    }
}
