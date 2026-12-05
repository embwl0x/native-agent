import Darwin
import Foundation
// Blueprint: | `NativeMessagingFramingError.swift` | Report native-message framing failures |

public enum NativeMessagingFramingError: Error, Equatable, LocalizedError, Sendable {
    case unexpectedEndOfFile
    case emptyMessage
    case messageTooLarge(actual: Int, maximum: Int)
    case invalidJSON
    case topLevelJSONMustBeObject

    public var errorDescription: String? {
        switch self {
        case .unexpectedEndOfFile:
            return "Native-messaging input ended inside a frame."
        case .emptyMessage:
            return "Native-messaging frames cannot be empty."
        case let .messageTooLarge(actual, maximum):
            return "Native-messaging frame is \(actual) bytes; maximum is \(maximum)."
        case .invalidJSON:
            return "Native-messaging payload is not valid JSON."
        case .topLevelJSONMustBeObject:
            return "Native-messaging payload must be a top-level JSON object."
        }
    }
}
