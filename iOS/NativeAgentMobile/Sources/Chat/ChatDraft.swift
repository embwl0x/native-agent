import Foundation
import NativeAgentShared
// Blueprint: | `ChatDraft.swift` | What is in the box and not sent, kept by pairing and conversation with its photos, its files and what the user holds |

struct ChatDraft: Equatable, Sendable {
    var pairing: String
    var session: String
    var text: String
    var attachments: [MultimodalAttachment]
    var controls: ChatRuntimeControls
    var inHand: InHand? = nil

    var isEmpty: Bool { text.isEmpty && attachments.isEmpty && inHand == nil }

    var hasContent: Bool { !attachments.isEmpty || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    static func words(_ text: String, attachments: [MultimodalAttachment]) -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.isEmpty else { return clean }
        return attachments.count == 1 ? "Look at this attachment." : "Look at these attachments."
    }

    func isInPlace(of other: ChatDraft) -> Bool { pairing == other.pairing && session == other.session }

    func followed(by later: ChatDraft) -> ChatDraft? {
        guard later.inHand == nil || later.inHand == inHand else { return nil }
        var both = later
        if text != later.text { both.text = [text, later.text].filter { !$0.isEmpty }.joined(separator: "\n") }
        both.inHand = later.inHand ?? inHand
        let mine = Set(attachments.map(\.id))
        both.attachments = attachments + later.attachments.filter { !mine.contains($0.id) }
        return both
    }
}

extension ChatDraft: Codable {
    private enum CodingKeys: String, CodingKey { case pairing, session, text, attachments, controls, inHand }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(pairing, forKey: .pairing)
        try c.encode(session, forKey: .session)
        try c.encode(text, forKey: .text)
        try c.encode(attachments.map(\.withoutBytes), forKey: .attachments)
        try c.encode(controls, forKey: .controls)
        try c.encodeIfPresent(inHand, forKey: .inHand)
    }
}
