import Foundation
import PersistenceCore
// Blueprint: | `BrowserCompletionProjectionError.swift` | Browser completion committed with a receipt projection error |

public struct BrowserCompletionProjectionError: Error, LocalizedError {
    public let run: JSONValue
    public let underlyingError: any Error
    public var errorDescription: String? {
        """
            Browser completion committed; its receipt projection is unavailable: \(underlyingError.localizedDescription). Inspect the \
            canonical run before repeating the action.
            """
    }
}
