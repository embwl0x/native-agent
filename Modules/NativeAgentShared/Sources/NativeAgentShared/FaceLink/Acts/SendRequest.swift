import Foundation
// Blueprint: | `SendRequest.swift` | Session-bound draft send, its options, the message id the face drew it under, when the user submitted it, what they held in that conversation then and what the agent's card showed beside their words |

public struct SendRequest: Codable, Sendable, Equatable {
    public var session: String?
    public var text: String
    public var attachments: [FaceAttachment]
    public var expectedSelection: String?
    public var options: FaceSendOptions
    public var messageID: String?
    public var submittedAt: Date?
    public var inHand: InHand?
    public var cardShown: String?
    public var viewpoint: MessageViewpoint?
    public init(session: String?, text: String, attachments: [FaceAttachment], expectedSelection: String?,
                options: FaceSendOptions, messageID: String? = nil, submittedAt: Date? = nil, inHand: InHand? = nil, cardShown: String? = nil,
                viewpoint: MessageViewpoint? = nil) {
        self.session = session
        self.text = text
        self.attachments = attachments
        self.expectedSelection = expectedSelection
        self.options = options
        self.messageID = messageID
        self.submittedAt = submittedAt
        self.inHand = inHand
        self.cardShown = cardShown
        self.viewpoint = viewpoint
    }
}
