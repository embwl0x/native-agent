// Blueprint: | `MakePreviewFace.swift` | The Make version on screen: its kind and type from its bytes, its granted files, its reading state and, for a live view, the page it stands on |

extension MakePreviewFace {
    public static let wordsLimit = 2_000_000
}

public struct MakePreviewFace: FaceValue {
    public var reference: String
    public var version: String
    public var kind: String?
    public var type: String?
    public var text: String?
    public var resources: [ResourceGrant]
    public var revision: String?
    public var state: FaceReadState
    public var page: String?
    public init(reference: String, version: String, kind: String?, type: String? = nil, text: String?, resources: [ResourceGrant], revision: String?,
                state: FaceReadState, page: String? = nil) {
        self.reference = reference
        self.version = version
        self.kind = kind
        self.type = type
        self.text = text
        self.resources = resources
        self.revision = revision
        self.state = state
        self.page = page
    }
}
