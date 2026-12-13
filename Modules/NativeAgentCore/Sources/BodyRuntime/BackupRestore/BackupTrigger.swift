// Blueprint: | `BackupTrigger.swift` | Backup trigger wire values |

public enum BackupTrigger: String, Codable, Sendable {
    case daily
    case identity = "identity change"
    case current
}
