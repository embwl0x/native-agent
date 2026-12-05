import Foundation
// Blueprint: | `ComposerSnapshot.swift` | Draft text, revision, edit time and attachments |

public struct ComposerSnapshot: Codable, Sendable, Equatable {
    public var session: String
    public var text: String
    public var revision: UInt64
    public var editedAt: Date?
    public var attachments: [FaceAttachment]
    public init(session: String, text: String, revision: UInt64, editedAt: Date?, attachments: [FaceAttachment]) {
        self.session = session
        self.text = text
        self.revision = revision
        self.editedAt = editedAt
        self.attachments = attachments
    }
}
