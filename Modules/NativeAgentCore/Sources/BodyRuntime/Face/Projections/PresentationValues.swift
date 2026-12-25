import Foundation
// Blueprint: | `PresentationValues.swift` | Display-string truncation |

extension String {
    public func truncated(to limit: Int, suffix: String = "…") -> String {
        guard count > limit else { return self }
        return String(prefix(limit)) + suffix
    }
}
