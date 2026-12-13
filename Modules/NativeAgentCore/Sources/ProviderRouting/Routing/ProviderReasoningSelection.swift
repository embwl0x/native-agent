import Foundation
// Blueprint: | `ProviderReasoningSelection.swift` | Preserves an explicit effort or the row's declared default; capability admission belongs to routing |

public func normalizedReasoningEffort(preferred: String?, selected: String) -> String {
    selected.isEmpty ? (preferred ?? "") : selected
}
