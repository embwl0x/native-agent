import Foundation
// Blueprint: | `DeviceSyncSendOutcomeUnknown.swift` | Signed send with unresolved delivery and what broke the save |

public struct DeviceSyncSendOutcomeUnknown: Error, LocalizedError, Sendable {
    public let message: String
    public let cause: DeviceSyncError?
    public init(message: String, cause: DeviceSyncError? = nil) {
        self.message = message
        self.cause = cause
    }
    public var errorDescription: String? { message }
}
