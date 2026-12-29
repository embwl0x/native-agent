import Foundation
import NativeAgentShared
// Blueprint: | `ChatHeld.swift` | The one saved record of what the user wrote on this phone: messages the Mac has not taken, unsent speech, drafts, reading places, taken-in shares and the identities of messages let go, always written together |

struct ChatHeld: Sendable {
    var outgoing: [OutgoingSend] = []
    var unsentSpeech: [UnsentSpeech] = []
    var drafts: [ChatDraft] = []
    var releasedIDs: [String] = []
    var importedShares: [String] = []
    var readingMarks: [ReadingMark]?

    var attachments: [MultimodalAttachment] { outgoing.flatMap(\.attachments) + drafts.flatMap(\.attachments) + unsentSpeech.flatMap { $0.draft?.attachments ?? [] } }
}

extension ChatHeld: Codable {}
