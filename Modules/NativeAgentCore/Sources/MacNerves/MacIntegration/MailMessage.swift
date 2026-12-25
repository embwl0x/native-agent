import PersistenceCore
// Blueprint: | `MailMessage.swift` | A mail as every mail action answers and takes it, and the flat fields a saved place keeps of it |

package struct MailMessage: DoorThing {
    package struct Attachment: Codable, Sendable {
        package let filename: String
        package let contentType: String?
        package let size: Int64?
        package let index: Int?
    }

    package static let kind = "mail"
    package static let identity = "message_id"
    package static let seen = ["expected_message_id", "expected_account", "expected_account_id", "position", "scope"]

    package let messageID: Int64
    package let expectedMessageID: String
    package let expectedAccount: String?
    package let expectedAccountID: String?
    package let position: Int?
    package let scope: String
    package let subject: String?
    package let sender: String?
    package let date: String?
    package let unread: Bool?
    package let category: String?
    package let attachmentNames: [String]?
    package let to: String?
    package let cc: String?
    package let replyTo: String?
    package let body: String?
    package let bodyOffset: Int?
    package let bodyEnd: Int?
    package let bodyTotal: Int?
    package let bodyComplete: Bool?
    package let bodyTables: JSONValue?
    package let truncated: Bool?
    package let attachments: [Attachment]?
    package let verification: String?
    package let status: String?
    package let reason: String?
    package let error: String?
    package let readRef: String?

    package static func flat(_ input: [String: JSONValue]) -> [String: JSONValue] {
        guard case .object(let mail)? = input[identity] else { return input }
        return input.merging(mail) { _, own in own }
    }
}
