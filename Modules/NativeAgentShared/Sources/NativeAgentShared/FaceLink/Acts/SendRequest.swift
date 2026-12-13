// Blueprint: | `SendRequest.swift` | Session-bound draft send, its options and the message id the face drew it under |

public struct SendRequest: Codable, Sendable, Equatable {
    public var session: String?
    public var text: String
    public var attachments: [FaceAttachment]
    public var expectedSelection: String?
    public var options: FaceSendOptions
    public var messageID: String?
    public init(session: String?, text: String, attachments: [FaceAttachment], expectedSelection: String?,
                options: FaceSendOptions, messageID: String? = nil) {
        self.session = session
        self.text = text
        self.attachments = attachments
        self.expectedSelection = expectedSelection
        self.options = options
        self.messageID = messageID
    }
}
