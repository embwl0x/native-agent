import Foundation
// Blueprint: | `DocumentRequest.swift` | Session or document subject and requested presentation |

public struct DocumentRequest: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var subject: DocumentSubject
    public var expectedCall: PartFace.Call?
    public var revision: String?
    public var textOnly: Bool?
    public var presentation: Bool?
    public var pageRead: FaceReadRequest?
    public var release: Bool?
    public init(id: UUID, subject: DocumentSubject, expectedCall: PartFace.Call? = nil, revision: String? = nil, textOnly: Bool? = nil,
                presentation: Bool? = nil, pageRead: FaceReadRequest? = nil, release: Bool? = nil) {
        self.id = id
        self.subject = subject
        self.expectedCall = expectedCall
        self.revision = revision
        self.textOnly = textOnly
        self.presentation = presentation
        self.pageRead = pageRead
        self.release = release
    }
}
