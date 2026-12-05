// Blueprint: | `ContactSendRequest.swift` | Contact target and outgoing message |

public struct ContactSendRequest: Codable, Sendable, Equatable {
    public var contact: String
    public var text: String
    public var session: String?
    public init(contact: String, text: String, session: String?) {
        self.contact = contact
        self.text = text
        self.session = session
    }
}
