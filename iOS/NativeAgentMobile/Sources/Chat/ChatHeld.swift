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

    func settled() -> ChatHeld {
        var held = self
        held.outgoing = outgoing.map { (try? OutgoingAttachments.filled($0)) ?? $0 }
        for index in held.drafts.indices {
            held.drafts[index].attachments = (try? OutgoingAttachments.read(held.drafts[index].attachments)) ?? held.drafts[index].attachments
        }
        for index in held.unsentSpeech.indices {
            guard let files = held.unsentSpeech[index].draft?.attachments else { continue }
            held.unsentSpeech[index].draft?.attachments = (try? OutgoingAttachments.read(files)) ?? files
        }
        return held
    }
}

extension ChatHeld: Codable {}
