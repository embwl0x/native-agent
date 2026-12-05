// Blueprint: | `MakeShelfFace.swift` | Make versions and inventory reading state |

public struct MakeShelfFace: FaceValue {
    public var versions: [FaceMakeVersion]
    public var newest: String?
    public var state: FaceReadState
    public init(versions: [FaceMakeVersion], newest: String?, state: FaceReadState) {
        self.versions = versions
        self.newest = newest
        self.state = state
    }
}
