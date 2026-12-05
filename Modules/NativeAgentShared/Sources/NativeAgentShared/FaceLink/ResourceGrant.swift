import Foundation
// Blueprint: | `ResourceGrant.swift` | Named resource bookmark and access mode |

/// A file handed between the agent's body and window, which are separate apps: a plain bookmark, which any process resolves;
/// an app-scoped (security-scoped) bookmark resolves only in the app that made it.
public struct ResourceGrant: Codable, Sendable, Equatable {
    public var id: UUID
    public var name: String
    public var bookmark: Data
    public var writable: Bool
    public init(id: UUID, name: String, bookmark: Data, writable: Bool) {
        self.id = id
        self.name = name
        self.bookmark = bookmark
        self.writable = writable
    }
}
