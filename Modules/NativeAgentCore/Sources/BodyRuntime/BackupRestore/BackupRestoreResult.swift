// Blueprint: | `BackupRestoreResult.swift` | Trust backup installation, restart and inspection results. |

public struct BackupRestoreResult: Codable, Hashable, Sendable {
    public var id: String
    public var restored: [String]
    public var restoredAt: String
    public var requiresRestart: Bool = false
    public var notCarried: [String] = []
    public var kept: [String]?
    public var notKept: [String]?
}
