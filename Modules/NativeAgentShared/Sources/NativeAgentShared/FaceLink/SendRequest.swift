// Blueprint: | `SendRequest.swift` | Session-bound draft send and its options |

public struct SendRequest: Codable, Sendable, Equatable {
    public var session: String?
    public var text: String
    public var attachments: [FaceAttachment]
    public var expectedSelection: String?
    public var options: FaceSendOptions
    public init(session: String?, text: String, attachments: [FaceAttachment], expectedSelection: String?,
                options: FaceSendOptions) {
        self.session = session
        self.text = text
        self.attachments = attachments
        self.expectedSelection = expectedSelection
        self.options = options
    }
}
