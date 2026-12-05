// Blueprint: | `ComposerAcceptedEdit.swift` | Accepted draft revision and identity |

public struct ComposerAcceptedEdit: Codable, Sendable, Equatable {
    public var session: String
    public var text: String
    public var revision: UInt64
    public var attachmentIDs: [String]
    public init(session: String, text: String, revision: UInt64, attachmentIDs: [String]) {
        self.session = session
        self.text = text
        self.revision = revision
        self.attachmentIDs = attachmentIDs
    }
}
