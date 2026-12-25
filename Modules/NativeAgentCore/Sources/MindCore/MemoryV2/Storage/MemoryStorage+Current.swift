import Foundation
import PersistenceCore
// Blueprint: | `MemoryStorage+Current.swift` | What a current memory is: one awaiting admission or superseded keeps its row, history and links and isn't one |

extension MemoryStorage {
    static func currentMemorySQL(_ row: String = "") -> String {
        """
        \(row)status = 'active' AND \(row)lifecycle NOT IN \(MemoryLifecycle.recallExcludedSQL)
        AND (CASE WHEN json_valid(\(row)metadata_json) THEN json_extract(\(row)metadata_json, '$.\(pendingAdmissionKey)') END) IS NOT 1
        """
    }
}
