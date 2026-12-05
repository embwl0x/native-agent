import Foundation
import PersistenceCore
// Blueprint: | `ProviderGroupWriteFailure.swift` | Provider group write failure and projection state |

public struct ProviderGroupWriteFailure: LocalizedError, Sendable {
    public let detail: String
    public let forwardIntent: JSONValue
    public let intentStatus: String
    public let projectionsCommitted: [String]
    public let projectionsPending: [String]
    public let projectionsUnknown: [String]
    public let surfacesPendingRecovery: [String]
    public var errorDescription: String? { detail }
}
