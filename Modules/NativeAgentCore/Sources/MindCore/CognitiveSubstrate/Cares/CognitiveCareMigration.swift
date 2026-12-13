import Foundation
// Blueprint: | `CognitiveCareMigration.swift` | Persisted care seed and import marker fields |

public struct CognitiveCareMigration: Sendable, Equatable, Codable {
    public var id: UUID
    public var migratedAt: Date
    public var migrated: Int
    public var dropped: Int
    public var lifeReadAt: Date?
    public var groupsRan: [String]
    public var groupsFailed: [String: String]
}
