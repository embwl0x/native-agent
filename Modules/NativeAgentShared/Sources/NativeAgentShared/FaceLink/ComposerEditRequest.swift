import Foundation
// Blueprint: | `ComposerEditRequest.swift` | Draft and compare-and-set identity |

public struct ComposerEditRequest: Codable, Sendable, Equatable {
    public var session: String
    public var text: String
    public var attachments: [FaceAttachment]
    public var expectedRevision: UInt64
    public var expectedEditedAt: Date?
    public var existingAttachmentIDs: [String]
    public init(session: String, text: String, attachments: [FaceAttachment], expectedRevision: UInt64, expectedEditedAt: Date?,
                existingAttachmentIDs: [String]) {
        self.session = session
        self.text = text
        self.attachments = attachments
        self.expectedRevision = expectedRevision
        self.expectedEditedAt = expectedEditedAt
        self.existingAttachmentIDs = existingAttachmentIDs
    }
}
