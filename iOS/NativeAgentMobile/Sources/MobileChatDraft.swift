import Foundation
import Observation
// Blueprint: | `MobileChatDraft.swift` | Observable phone composer draft |

@Observable
final class MobileChatDraft {
    var text = "" {
        didSet {
            if isEmpty != text.isEmpty { isEmpty = text.isEmpty }
            let hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if self.hasText != hasText { self.hasText = hasText }
        }
    }
    private(set) var isEmpty = true
    private(set) var hasText = false
}
