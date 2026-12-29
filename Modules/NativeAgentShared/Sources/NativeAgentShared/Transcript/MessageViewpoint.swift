import Foundation
// Blueprint: | `MessageViewpoint.swift` | The newest answer with words in sight, their byte range and prefix fingerprint, and any act shown at Send |

public struct MessageViewpoint: Codable, Hashable, Sendable {
    public static let key = "viewpoint"
    public let session: String
    public let answer: String?
    public let revision: Revision?
    public let operation: Operation?

    public struct Revision: Codable, Hashable, Sendable {
        public let bytes: Int
        public let digest: String
        public let from: Int?
    }

    public struct Operation: Codable, Hashable, Sendable {
        public let turn: String?
        public let run: String?
        public let invocation: String

        public init(turn: String? = nil, run: String? = nil, invocation: String) {
            self.turn = turn
            self.run = run
            self.invocation = invocation
        }
    }

    public func checked(in room: String) -> Self? {
        guard session == room, !room.isEmpty, answer != nil || operation != nil,
              [answer, operation?.turn, operation?.run, operation?.invocation].compactMap({ $0 }).allSatisfy({
                  !$0.isEmpty && $0.utf8.count <= 256 && !$0.contains(where: \.isNewline)
              }) else { return nil }
        if let operation, (operation.turn == nil) == (operation.run == nil) { return nil }
        if let revision, answer == nil || revision.bytes < 0 || revision.digest.utf8.count != 64 { return nil }
        if let revision, let from = revision.from, from < 0 || from >= revision.bytes { return nil }
        return self
    }

    public static func sent(in metadata: [String: String], session: String) -> Self? {
        guard let raw = metadata[key], raw.utf8.count <= 4096 else { return nil }
        return (try? JSONDecoder().decode(Self.self, from: Data(raw.utf8)))?.checked(in: session)
    }

    public func send(in metadata: inout [String: String]) throws {
        guard checked(in: session) != nil else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        metadata[Self.key] = String(decoding: try encoder.encode(self), as: UTF8.self)
    }
}

extension MessageViewpoint {
    public init(from decoder: any Decoder) throws {
        do {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            try self.init(session: fields.decode(String.self, forKey: .session),
                          answer: fields.decodeIfPresent(String.self, forKey: .answer),
                          revision: fields.decodeIfPresent(Revision.self, forKey: .revision),
                          operation: fields.decodeIfPresent(Operation.self, forKey: .operation))
        } catch {
            self.init(session: "", answer: nil, revision: nil, operation: nil)
        }
    }
}

extension TranscriptReaderCore {
    public func viewpoint(in session: String, operation: MessageViewpoint.Operation?,
                          answer: (String) -> (id: String, text: String)?) -> MessageViewpoint? {
        guard isSeen, !pendingOpen, !isApplyingStep else { return nil }
        let parts = revealBottom.map { inSight(above: $0) } ?? []
        var id: String?
        var revision: MessageViewpoint.Revision?
        if let part = parts.last(where: {
            let block = shown.blocks[$0.position]
            return block.isAnswerText && block.foldGroup == nil
        }) {
            let block = shown.blocks[part.position]
            let row: (id: String, text: String)?
            if let live, live.messageID == block.messageID {
                row = (live.messageID, live.target)
            } else {
                row = answer(block.messageID)
            }
            if let row, let seen = seenRevision(block, part.characters, in: row.text) {
                id = row.id
                revision = seen
            }
        }
        return MessageViewpoint(session: session, answer: id, revision: revision, operation: operation).checked(in: session)
    }

    private func seenRevision(_ block: TranscriptBlock, _ range: Range<Int>, in text: String) -> MessageViewpoint.Revision? {
        guard let glyphs = native[block.id]?.body.string else { return nil }
        let opening = TranscriptBlockID.words(block.messageID, 0)
        let first: Int?, last: Int?
        if let stretch {
            first = stretch.position(of: opening)
            last = stretch.position(of: block.id)
        } else {
            first = index[opening]
            last = index[block.id]
        }
        guard let first, let last, first <= last else { return nil }
        var cursor = text.startIndex
        var ordinal = 0
        for position in first...last {
            let piece = stretch?.paragraphs[position].block ?? shown.blocks[position]
            guard piece.messageID == block.messageID, piece.id == TranscriptBlockID.words(block.messageID, ordinal) else { continue }
            ordinal += 1
            guard !piece.source.isEmpty else { continue }
            while cursor < text.endIndex, text[cursor].isWhitespace, text[cursor] != piece.source.first {
                cursor = text.index(after: cursor)
            }
            guard text[cursor...].utf8.starts(with: piece.source.utf8) else { return nil }
            if piece.id == block.id {
                let offset = text.utf8.distance(from: text.startIndex, to: cursor)
                return block.revision(in: text, glyphs: glyphs, offset: offset, visible: range)
            }
            cursor = text.utf8.index(cursor, offsetBy: piece.source.utf8.count)
            guard cursor.samePosition(in: text) != nil else { return nil }
        }
        return nil
    }
}

private extension TranscriptBlock {
    func revision(in text: String, glyphs: String, offset: Int, visible: Range<Int>) -> MessageViewpoint.Revision? {
        guard let range = Range(NSRange(visible), in: glyphs) else { return nil }
        let end: Int
        if range.upperBound == glyphs.endIndex {
            end = source.utf8.count
        } else if glyphs.utf8.elementsEqual(source.utf8) {
            end = glyphs.utf8.distance(from: glyphs.startIndex, to: range.upperBound)
        } else {
            guard case .mapped(let cuts) = TranscriptRevealMapping(self, rendered: glyphs),
                  let cut = cuts.last(where: { $0.utf16End == visible.upperBound }) else { return nil }
            end = cut.markdownEnd
        }
        guard end > 0, end <= source.utf8.count,
              let prefix = String(bytes: text.utf8.prefix(offset + end), encoding: .utf8) else { return nil }
        var start = prefix.endIndex
        for glyph in glyphs[range].reversed() {
            guard start > prefix.startIndex else { break }
            let before = prefix.index(before: start)
            guard prefix[before] == glyph || (glyph == "\u{2028}" && prefix[before].isNewline) else { break }
            start = before
        }
        let from = prefix.utf8.distance(from: prefix.startIndex, to: start)
        return .init(bytes: prefix.utf8.count, digest: SHA256Hex.of(utf8: prefix),
                     from: from >= offset && start < prefix.endIndex ? from : nil)
    }
}
