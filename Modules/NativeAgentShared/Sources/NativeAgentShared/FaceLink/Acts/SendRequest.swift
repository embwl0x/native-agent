import Foundation
// Blueprint: | `SendRequest.swift` | Session-bound draft send, its options, the message id the face drew it under and when the user submitted it |

public struct SendRequest: Codable, Sendable, Equatable {
    public var session: String?
    public var text: String
    public var attachments: [FaceAttachment]
    public var expectedSelection: String?
    public var options: FaceSendOptions
    public var messageID: String?
    public var submittedAt: Date?
    public init(session: String?, text: String, attachments: [FaceAttachment], expectedSelection: String?,
                options: FaceSendOptions, messageID: String? = nil, submittedAt: Date? = nil) {
        self.session = session
        self.text = text
        self.attachments = attachments
        self.expectedSelection = expectedSelection
        self.options = options
        self.messageID = messageID
        self.submittedAt = submittedAt
    }
}
