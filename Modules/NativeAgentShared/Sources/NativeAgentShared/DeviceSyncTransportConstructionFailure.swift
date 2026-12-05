import Foundation
// Blueprint: | `DeviceSyncTransportConstructionFailure.swift` | Transport configuration and entitlement failures |

public enum DeviceSyncTransportConstructionFailure: Error, LocalizedError, Sendable {
    case unsupportedSelection(String?)
    case missingEntitlement
    case missingContainer(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedSelection(let value):
            return "CloudKit transport configuration is invalid (\(value ?? "missing")). Install a NativeAgent build configured for CloudKit."
        case .missingEntitlement:
            return "CloudKit transport cannot start because its iCloud service entitlement is absent. Install a correctly signed NativeAgent build."
        case .missingContainer(let identifier):
            return "CloudKit transport cannot start because container '\(identifier)' is not entitled. Install a NativeAgent build signed for this container."
        }
    }
}
