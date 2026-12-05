// Blueprint: | `FaceResolvedAttachment.swift` | Display source and media kind for an attachment |

public struct FaceResolvedAttachment: Codable, Sendable, Equatable {
    public var id: String
    public var message: String
    public var kind: String
    public var title: String
    public var text: String?
    public var resource: ResourceGrant?
    public var card: PartFace?
    public var secureCard: SecureCardFace?
    public var failure: WireFailure?
    public var preview: TranscriptAttachmentPreview?
    public init(id: String, message: String, kind: String, title: String, text: String?, resource: ResourceGrant?, card: PartFace?,
                failure: WireFailure?, secureCard: SecureCardFace? = nil, preview: TranscriptAttachmentPreview? = nil) {
        self.id = id
        self.message = message
        self.kind = kind
        self.title = title
        self.text = text
        self.resource = resource
        self.card = card
        self.secureCard = secureCard
        self.failure = failure
        self.preview = preview
    }
}
