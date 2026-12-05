// Blueprint: | `JobPermissionRequest.swift` | Job permission request identity, title and subject. |

public struct JobPermissionRequest: Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var subject: String?
    public init(id: String, title: String, subject: String? = nil) { self.id = id; self.title = title; self.subject = subject }
}
