import CoreGraphics
// Blueprint: | `FaceResolvedAttachment.swift` | Display source, media kind, for a picture its upright size in pixels, for anything drawn as itself its shape and for a shown view its drawing |

public struct FaceResolvedAttachment: Codable, Sendable, Equatable {
    public var id: String
    public var attachment: String?
    public var mark: InHand?
    public var message: String
    public var kind: String
    public var title: String
    public var text: String?
    public var folder: Bool?
    public var resource: ResourceGrant?
    public var card: PartFace?
    public var secureCard: SecureCardFace?
    public var failure: WireFailure?
    public var preview: TranscriptAttachmentPreview?
    public var pixels: CGSize?
    public var shape: ThingShape?
    public var made: MadeVersion?
    public var view: ViewDrawing?
    public static let gone = "attachment_gone"
    public var isGone: Bool { failure?.code == Self.gone }
    public init(id: String, message: String, kind: String, title: String, text: String?, resource: ResourceGrant?, card: PartFace?,
                failure: WireFailure?, secureCard: SecureCardFace? = nil, preview: TranscriptAttachmentPreview? = nil,
                pixels: CGSize? = nil, shape: ThingShape? = nil, made: MadeVersion? = nil, attachment: String? = nil, view: ViewDrawing? = nil) {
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
        self.pixels = pixels
        self.shape = shape
        self.made = made
        self.attachment = attachment
        self.view = view
    }
}
