import Foundation
import NativeAgentShared
import Observation
// Blueprint: | `MobileChatDraft.swift` | The phone composer's draft, with what the user holds as they write: a letter typed stays in the field, and only words put in from elsewhere draw it again |

@MainActor
@Observable
final class MobileChatDraft {
    var session: String?
    var preparing: ChatBox.AttachmentSource?
    @ObservationIgnored private(set) var text = ""
    private(set) var timesPut = 0
    var inHand: InHand?
    @ObservationIgnored var changed: ((String) -> Void)?
    private(set) var isEmpty = true
    private(set) var hasText = false

    func typed(_ words: String) {
        guard words != text else { return }
        text = words
        if isEmpty != words.isEmpty { isEmpty = words.isEmpty }
        let hasText = !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if self.hasText != hasText { self.hasText = hasText }
        changed?(words)
    }

    func put(_ words: String) {
        guard words != text else { return }
        timesPut += 1
        typed(words)
    }
}
