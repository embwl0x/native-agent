// Blueprint: | `ContactSendRequest.swift` | Contact target, outgoing message and the identity its line keeps |

public struct ContactSendRequest: Codable, Sendable, Equatable {
    public var contact: String
    public var text: String
    public var session: String?
    public var messageID: String?
    public init(contact: String, text: String, session: String?, messageID: String? = nil) {
        self.contact = contact
        self.text = text
        self.session = session
        self.messageID = messageID
    }
}
