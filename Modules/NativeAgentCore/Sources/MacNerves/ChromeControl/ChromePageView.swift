import Foundation
import PersistenceCore
// Blueprint: | `ChromePageView.swift` | `ChromePageView`; whether a Chrome read is the page itself or a look inside it |

package enum ChromePageView {
    package static func isWhole(_ snapshot: [String: JSONValue]) -> Bool {
        guard case .object(let reading)? = snapshot["reading"] else { return true }
        if case .object? = reading["find"] { return false }
        guard case .object(let cursor)? = reading["cursor"] else { return true }
        return cursor["viewportObservationId"] != nil && cursor["position"] == nil && cursor["find"] == nil
    }
}
