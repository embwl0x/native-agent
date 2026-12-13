import Foundation
// Blueprint: | `ComposerAcceptedEdit.swift` | Accepted draft revision and identity |

public struct ComposerAcceptedEdit: Codable, Sendable, Equatable {
    public var session: String
    public var text: String
    public var revision: UInt64
    public var attachmentIDs: [String]
    public var editedAt: Date?

    public init(_ snapshot: ComposerSnapshot) {
        session = snapshot.session
        text = snapshot.text
        revision = snapshot.revision
        attachmentIDs = snapshot.attachments.map(\.id)
        editedAt = snapshot.editedAt
    }
}
