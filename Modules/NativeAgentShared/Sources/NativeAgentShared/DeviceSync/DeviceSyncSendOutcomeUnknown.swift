import Foundation
// Blueprint: | `DeviceSyncSendOutcomeUnknown.swift` | Signed send with unresolved delivery |

public struct DeviceSyncSendOutcomeUnknown: Error, LocalizedError, Sendable {
    public let message: String
    public init(message: String) { self.message = message }
    public var errorDescription: String? { message }
}
