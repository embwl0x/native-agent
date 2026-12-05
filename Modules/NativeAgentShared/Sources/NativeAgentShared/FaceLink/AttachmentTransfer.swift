import Foundation
// Blueprint: | `AttachmentTransfer.swift` | Transfer identity and attachment payload |

public struct AttachmentTransfer: Codable, Sendable, Equatable {
    public var id: UUID
    public var session: String?
    public var attachment: FaceAttachment
    public init(id: UUID, session: String?, attachment: FaceAttachment) {
        self.id = id
        self.session = session
        self.attachment = attachment
    }
}
