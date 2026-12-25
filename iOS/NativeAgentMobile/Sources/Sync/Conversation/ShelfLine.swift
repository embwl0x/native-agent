import Foundation
import NativeAgentShared
// Blueprint: | `ShelfLine.swift` | One projected message and its files from a sealed record. The same visible words feed the phone index, the matching excerpt and the opened message. A file hit carries its own slot and rendition |

struct ShelfPage: Sendable {
    var hits: [ShelfHit] = []
    var next: ZoneStore.SearchPlace?
    var incomplete = false
}

struct ShelfHit: Identifiable, Sendable {
    struct ID: Hashable {
        let conversation: String
        let message: UUID
        let attachment: String?
    }

    let line: ShelfLine
    let excerpt: String
    let attachment: ChatAttachmentSummary?
    var file: ConversationFile? { attachment?.file }

    var id: ID { ID(conversation: line.conversation, message: line.id, attachment: attachment?.id) }
}

struct ShelfLine: Sendable {
    let zone: String
    let seal: String
    let conversation: String
    let id: UUID
    let isUser: Bool
    let attachments: [ChatAttachmentSummary]
    let text: String
    let readsInbox: Bool
    let date: Date

    var names: [String] { attachments.flatMap { names(of: $0) } }

    static func lines(_ piece: ConversationPiece?, in thing: ZoneThing, zone: String,
                      inbox: MobileTranscriptInbox) throws -> [ShelfLine] {
        guard let piece else { return [] }
        guard let session = thing.session else { throw CocoaError(.fileReadCorruptFile) }
        let records = piece.record.map { [$0] } ?? []
        let rows = MobileTranscriptRow.rows(records: records, messages: piece.messages)
        let messages = Dictionary(piece.messages.map { ($0.id.uuidString, $0) }, uniquingKeysWith: { _, last in last })
        var data = TranscriptAttachmentData(messages: messages,
            rowContent: Dictionary(rows.map { ($0.id, $0.content) }, uniquingKeysWith: { _, last in last }),
            asked: MobileTranscriptPreparation.questions(records), inbox: inbox)
        if let record = piece.record {
            var faces = MobileTranscriptPreparation.Faces()
            try faces.read(record, into: &data, reusing: .init())
        }
        let slots = data.cardSlots
        let phoneOnly = MobileTranscriptPreparation.isPhoneOnly(rows)
        let thread = TranscriptThread(groups: TranscriptGrouping.groups(rows), face: { $0.presented(phoneOnly: phoneOnly) },
                                      cards: { slots[$0] ?? [] })
        let blocks = TranscriptBuilder.build(thread, cache: TranscriptBuildCache()).blocks
        let readsInbox = !data.asked.isEmpty || slots.values.joined().contains(where: data.readsInbox)
        return try rows.map { row in
            guard let id = UUID(uuidString: row.id) else { throw CocoaError(.fileReadCorruptFile) }
            let message = messages[row.id]
            let passages = blocks.filter { $0.messageID == row.id }.compactMap { passage($0, in: data) }
            return ShelfLine(zone: zone, seal: thing.seal, conversation: session, id: id, isUser: row.role == "user",
                             attachments: message?.attachments ?? [], text: passages.joined(separator: "\n"),
                             readsInbox: readsInbox, date: message?.at ?? NativeTimestampFormat.parseISO8601FractionalFirst(row.createdAt) ?? thing.at)
        }
    }

    private static func passage(_ block: TranscriptBlock, in data: TranscriptAttachmentData) -> String? {
        let found: TranscriptFindText?
        if case .attachment(let ref) = block.kind {
            switch ref {
            case .table, .settings: found = TranscriptFindText(block)
            case .file, .image, .images, .shown, .open, .trouble: return nil
            case .card, .approval, .view, .envelope, .voice:
                switch TranscriptAttachmentModel(ref, in: data) {
                case .matter(let row): found = TranscriptFindText(card: row.mobileFace)
                case .view(let drawing, _): found = TranscriptFindText(view: drawing)
                case .viewElsewhere(let title): return title
                case .envelope(let text), .voice(_, let text, _): return text
                case .unavailable(let reason): return reason
                default: return nil
                }
            }
        } else { found = TranscriptFindText(block) }
        guard let found else { return nil }
        return found.pieces.map(\.text).joined(separator: found.part == .cell ? "\t" : " ")
    }

    private func names(of attachment: ChatAttachmentSummary) -> [String] {
        var names = [attachment.name]
        if let file = attachment.file?.said,
           !file.name.isEmpty, file.name != attachment.name { names.append(file.name) }
        return names
    }

    func hit(for attachment: ChatAttachmentSummary, named match: String? = nil) -> ShelfHit {
        ShelfHit(line: self, excerpt: match ?? attachment.name, attachment: attachment)
    }

    func hits(_ words: FindWords) -> [ShelfHit] {
        var hits: [ShelfHit] = []
        if let first = words.first(in: text) {
            let line = text as NSString
            let start = max(0, first.location - 32), end = min(line.length, NSMaxRange(first) + 96)
            let range = line.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end - start))
            let part = line.substring(with: range).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let excerpt = (start > 0 ? "…" : "") + part + (end < line.length ? "…" : "")
            hits.append(ShelfHit(line: self, excerpt: excerpt, attachment: nil))
        }
        for attachment in attachments {
            guard let matched = names(of: attachment).first(where: { words.first(in: $0) != nil }) else { continue }
            hits.append(hit(for: attachment, named: matched))
        }
        return hits
    }
}
