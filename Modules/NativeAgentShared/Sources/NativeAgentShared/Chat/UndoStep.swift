// Blueprint: | `UndoStep.swift` | One saved change by receipt, the owner's two observations and the name of a removed piece |

public struct UndoStep: Codable, Sendable, Hashable {
    public static let otherName = ".another"
    public let id: String
    public let action: String
    public let subject: String
    public let before: String
    public let after: String
    public let identity: String?
    public let name: String?
    public let versions: Int?

    public init(id: String, action: String, subject: String, before: String, after: String,
                identity: String? = nil, name: String? = nil, versions: Int? = nil) {
        (self.id, self.action, self.subject) = (id, action, subject)
        (self.before, self.after, self.identity) = (before, after, identity)
        (self.name, self.versions) = (name, versions)
    }

    public var trashed: Bool { action == "files.trash" || action == "make.remove" }
}
