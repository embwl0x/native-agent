// Blueprint: | `MakePreviewFace.swift` | Selected Make version and preview data |

extension MakePreviewFace {
    public static let wordsLimit = 2_000_000
}

public struct MakePreviewFace: FaceValue {
    public var reference: String
    public var version: String
    public var kind: String?
    public var text: String?
    public var resources: [ResourceGrant]
    public var revision: String?
    public var titleKey: FaceKey?
    public var state: FaceReadState
    public init(reference: String, version: String, kind: String?, text: String?, resources: [ResourceGrant], revision: String?,
                state: FaceReadState, titleKey: FaceKey? = nil) {
        self.reference = reference
        self.version = version
        self.kind = kind
        self.text = text
        self.resources = resources
        self.revision = revision
        self.titleKey = titleKey
        self.state = state
    }
}
