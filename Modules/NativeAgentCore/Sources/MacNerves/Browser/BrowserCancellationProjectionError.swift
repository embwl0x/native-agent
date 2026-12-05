import Foundation
import PersistenceCore
// Blueprint: | `BrowserCancellationProjectionError.swift` | Browser cancellation committed with a receipt projection error |

public struct BrowserCancellationProjectionError: Error, LocalizedError {
    public let run: JSONValue
    public let underlyingError: any Error
    public var errorDescription: String? { underlyingError.localizedDescription }
}
