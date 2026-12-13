// Blueprint: | `QuietTrustPresetOutcome.swift` | Receipt for applying a Trust preset |

public enum QuietTrustPresetOutcome: Sendable {
    case confirmationRequired
    case applied
    case failed(String)
}
