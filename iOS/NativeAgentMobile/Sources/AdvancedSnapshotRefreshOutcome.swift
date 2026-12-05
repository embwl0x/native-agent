// Blueprint: | `AdvancedSnapshotRefreshOutcome.swift` | Checked diagnostics snapshot refresh result |

enum AdvancedSnapshotRefreshOutcome: Equatable, Sendable {
    case refreshed
    case partial
    case unavailable
    case superseded
}
