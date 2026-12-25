// Blueprint: | `BackupTrigger.swift` | Why the daily rhythm makes a copy, as the cadence part answers it |

public enum BackupTrigger: String, Codable, Sendable {
    case daily
    case identity = "identity change"
    case current
}
