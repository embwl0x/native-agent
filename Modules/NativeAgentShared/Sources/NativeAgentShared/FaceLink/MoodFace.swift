// Blueprint: | `MoodFace.swift` | Current haze mood and priority |

public struct MoodFace: FaceValue {
    public var warmth: Double?
    public var state: FaceReadState
    public init(warmth: Double?, state: FaceReadState) {
        self.warmth = warmth
        self.state = state
    }
}
