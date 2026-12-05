// Blueprint: | `UpdateInteraction.swift` | Requested update interaction |

public enum UpdateInteraction: Codable, Sendable, Equatable {
    case permission(automaticChecks: Bool, automaticDownloads: Bool?, systemProfile: Bool)
    case cancel, install, dismiss, skip, retryTermination, acknowledge
}
