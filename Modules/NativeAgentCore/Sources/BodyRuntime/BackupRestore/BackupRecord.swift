import Foundation
// Blueprint: | `BackupRecord.swift` | Persisted Trust backup catalog metadata. |

public struct BackupRecord: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var reason: String
    public var scope: [String]
    public var path: String
    public var createdAt: String
    public var completedAt: String?
}
