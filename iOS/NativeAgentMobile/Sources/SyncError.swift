import Foundation
// Blueprint: | `SyncError.swift` | Phone syncing, delivery and persistence failures |

enum SyncError: LocalizedError {
    case notSetup
    case notSigned
    case responseUnconfirmed(String)
    case persistence(String)
    case busy(String)
    /// Pending canonical approval is neither success nor retryable transport failure.
    case approvalRequired(String, approvalID: String? = nil)
    case unsupported(String)
    case macRejected(String)
    /// Pre-dispatch refusal cannot settle an earlier retained request; responseUnconfirmed preserves its uncertainty.
    case sendFailed(String)

    var errorDescription: String? {
        switch self {
        case .notSetup:         return "iCloud sync not initialized. Reconnect to CloudKit."
        case .notSigned:        return IOSPairingPresentation.notSignedSyncMessage
        case .responseUnconfirmed(let msg): return msg
        case .persistence(let msg): return msg
        case .busy(let msg):    return msg
        case .approvalRequired(let msg, _): return msg
        case .unsupported(let msg): return msg
        case .macRejected(let msg): return msg
        case .sendFailed(let msg): return msg
        }
    }

    var approvalID: String? {
        if case .approvalRequired(_, let id) = self { return id }
        return nil
    }
}
