// Blueprint: | `SenseViewFace.swift` | Selected sense reading, resource grants and read state |

public struct SenseViewFace: FaceValue {
    public var senseID: String?
    public var version: Int?
    public var title: String?
    public var html: String?
    public var revision: String?
    public var resources: [ResourceGrant]
    public var state: FaceReadState
    public init(senseID: String?, version: Int?, title: String?, html: String?, revision: String?, resources: [ResourceGrant],
                state: FaceReadState) {
        self.senseID = senseID
        self.version = version
        self.title = title
        self.html = html
        self.revision = revision
        self.resources = resources
        self.state = state
    }
}
