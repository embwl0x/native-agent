import BodyRuntime
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `HeldRowMaker+Things.swift` | What a row's attachments are resolved to, once for the window that draws them and the find that reads them: each file's grant and a picture's size, each shown view's drawing, each card's and approval's Inbox row and a routed message's words; a step's things on their own, when the window asks or a find reads their names; and the pictures in a sitting's rows |

extension HeldRowMaker {
    @concurrent static func stepThings(_ message: ChatMessage, pictures: Bool = true) async -> [FaceResolvedAttachment] {
        (message.metadata?.shown ?? []).enumerated().compactMap { index, attachment in
            guard pictures || TranscriptAttachmentKind(type: attachment.type) != .image else { return nil }
            return resolved(attachment, id: TranscriptBlockID.shown(message.id, index), message: message, kind: attachment.type)
        }
    }

    @concurrent static func pictures(in messages: [ChatMessage]) async -> [FaceResolvedAttachment] {
        messages.flatMap { message in
            let own: [(PersistedAttachment, String)] = (message.metadata?.attachments ?? []).enumerated().map { ($1, TranscriptAttachmentKind.image.blockID(messageID: message.id, index: $0)) }
            let shown: [(PersistedAttachment, String)] = (message.metadata?.shown ?? []).enumerated().map { ($1, TranscriptBlockID.shown(message.id, $0)) }
            return (own + shown).filter { TranscriptAttachmentKind(type: $0.0.type) == .image }
                .map { resolved($0.0, id: $0.1, message: message, kind: TranscriptAttachmentKind.image.rawValue) }.filter { $0.failure == nil }
        }
    }

    static func things(_ message: ChatMessage, beside: RowBeside, pictures: Bool = true) -> [FaceResolvedAttachment] {
        var things: [FaceResolvedAttachment] = []
        for (index, attachment) in (message.metadata?.attachments ?? []).enumerated() {
            let drawn = TranscriptAttachmentKind(type: attachment.type)
            guard pictures || drawn != .image else { continue }
            things.append(resolved(attachment, id: drawn.blockID(messageID: message.id, index: index), message: message, kind: drawn.rawValue))
        }
        for shown in message.metadata?.views ?? [] { things.append(viewThing(shown, message: message.id, drawing: beside.drawings[shown.showing])) }
        for card in message.inlineCards {
            let answers = beside.asked["interaction:" + card.interaction.id]
            let face = card.face(answers: answers, sensesApart: true)
            let unanswerable = card.model.needsAttention && answers == nil && beside.issue != nil
            things.append(.init(id: TranscriptBlockID.card(card.interaction.id), message: message.id, kind: "card", title: card.model.title,
                text: nil, resource: nil, card: PartFace(sections: [.init(id: face.id, style: .list, rows: [face])] + sitting(card.model)),
                failure: unanswerable ? .init(code: "card_answers_unavailable", message: "This request's answers could not be read from Inbox.",
                    cause: beside.issue?.message, effects: .none) : nil, secureCard: card.secureFace))
        }
        if let approval = message.metadata?.approvalId, message.metadata?.isPendingApproval == true {
            let row = beside.asked[approval]
            things.append(.init(id: TranscriptBlockID.approval(message.id), message: message.id, kind: "approval", title: "Approval request",
                text: nil, resource: nil, card: row.map { PartFace(sections: [.init(id: $0.id, style: .list, rows: [$0])]) },
                failure: row == nil ? .init(code: "approval_presentation_unavailable", message: "This approval could not be read from Inbox.",
                    cause: beside.issue?.message, effects: .none) : nil))
        }
        if ChatShellConversationRow.isBridgeRouted(message.metadata?.origin), TranscriptRowFace.read(message).seat == .envelope {
            things.append(.init(id: TranscriptBlockID.words(message.id, 0), message: message.id, kind: "envelope", title: "Message",
                text: message.content, resource: nil, card: nil, failure: nil))
        }
        return things
    }

    private static func sitting(_ card: InlineCardModel) -> [PartFace.Section] {
        var sections: [PartFace.Section] = []
        if !card.senses.isEmpty { sections.append(.init(id: "senses:" + card.id, style: .list, rows: card.senses)) }
        if card.phone, let phone = PhoneInvite.section { sections.append(phone) }
        return sections
    }

    private static func viewThing(_ shown: ShownView, message: String, drawing: ViewDrawing?) -> FaceResolvedAttachment {
        .init(id: TranscriptBlockID.view(shown.showing), message: message, kind: "view", title: shown.title, text: nil, resource: nil, card: nil,
              failure: drawing == nil ? .init(code: "view_drawing_missing", message: ViewDrawing.missing(shown), cause: nil, effects: .none) : nil,
              view: drawing)
    }

    private static func resolved(_ attachment: PersistedAttachment, id: String, message: ChatMessage, kind: String) -> FaceResolvedAttachment {
        let title = attachment.name ?? attachment.id
        if attachment.mime == ChatAttachmentTypeResolver.folderMIME, attachment.path == nil {
            var thing = FaceResolvedAttachment(id: id, message: message.id, kind: kind, title: title, text: nil,
                                               resource: nil, card: nil, failure: nil)
            thing.folder = true
            return thing
        }
        do {
            let file = try AttachmentFiles.read(attachment, picture: kind == "image")
            return .init(id: id, message: message.id, kind: kind, title: title, text: kind == "voice" ? message.content : nil,
                         resource: file.grant, card: nil, failure: nil, pixels: file.pixels ?? attachment.shape?.size, shape: attachment.shape,
                         made: attachment.made, attachment: attachment.id)
        } catch {
            let gone = (error as? WireFailure)?.code == FaceResolvedAttachment.gone
            return .init(id: id, message: message.id, kind: kind, title: title, text: nil, resource: nil, card: nil,
                         failure: .init(code: gone ? FaceResolvedAttachment.gone : "attachment_read_failed",
                                        message: "The saved attachment could not be opened.", cause: error.localizedDescription, effects: .none))
        }
    }
}
