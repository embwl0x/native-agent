import SenseCore
import Foundation
// Blueprint: | `SwiftNativeMemoryV2+AdaptivePromoter.swift` | Recovers the canonical memory promoter for a data root |

extension SwiftNativeMemoryV2 {
    func owningDataRoot() async -> URL? {
        if let canonicalDataRoot { return canonicalDataRoot }
        if let storage {
            let directory = storage.path.deletingLastPathComponent()
            guard directory.lastPathComponent == "memory" else { return nil }
            return directory.deletingLastPathComponent()
        }
        return nil
    }
}
