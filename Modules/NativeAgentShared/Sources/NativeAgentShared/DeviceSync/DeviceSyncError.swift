import Foundation
// Blueprint: | `DeviceSyncError.swift` | Device-sync error vocabulary, user-facing detail and how long iCloud asked to be left alone |

public enum DeviceSyncError: Error, LocalizedError, Sendable {
    case notConfigured
    case unauthorized
    case account(DeviceSyncAccountFailure)
    case quotaExceeded
    case conflict
    case payloadTooLarge(actualBytes: Int, maximumBytes: Int)
    case transient(message: String, retryAfter: TimeInterval? = nil)
    case underlying(message: String)
    case pairedElsewhere
    case supersededStatusWrite

    public var isSupersededStatusWrite: Bool {
        if case .supersededStatusWrite = self { return true }
        return false
    }

    public static func retryAfter(_ error: any Error) -> TimeInterval? {
        switch error {
        case DeviceSyncError.transient(_, let seconds): seconds
        case let unknown as DeviceSyncSendOutcomeUnknown: unknown.cause.flatMap(retryAfter)
        default: nil
        }
    }

    public var snapshotRecoveryMessage: String {
        switch self {
        case .pairedElsewhere:
            return "In Connectors → iPhone on this Mac, choose Use my iPhone with this Mac."
        case .account, .unauthorized:
            return DeviceSyncAccountFailure.macMessage + "."
        case .quotaExceeded:
            return "Free some iCloud storage, then check Connection in Settings."
        case .transient, .conflict, .supersededStatusWrite:
            return "The Mac will try again on its next update; keep NativeAgent open."
        case .notConfigured, .payloadTooLarge, .underlying:
            return "Open Connection in Settings to check the Mac link."
        }
    }

    public var errorDescription: String? {
        switch self {
        case .notConfigured: return "device sync not configured (missing container or entitlements)"
        case .unauthorized: return "iCloud account unavailable"
        case .account(let failure): return failure.localizedDescription
        case .quotaExceeded: return "iCloud quota exceeded"
        case .conflict: return "device sync record conflict"
        case .payloadTooLarge(let actual, let maximum):
            let actualKB = max(1, actual / 1024)
            let maximumKB = maximum / 1024
            return "This message is too large for iCloud delivery (\(actualKB) KB; limit \(maximumKB) KB). Choose a smaller image or attachment."
        case .transient(let m, _): return "transient device sync error: \(m)"
        case .supersededStatusWrite: return "transient device sync error: CloudKit status write was superseded before sending."
        case .underlying(let m): return "device sync error: \(m)"
        case .pairedElsewhere: return "Your \(PhoneDevice.name) is paired with another Mac on this Apple Account."
        }
    }
}

