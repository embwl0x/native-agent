import Foundation
// Blueprint: | `TranscriptSaid.swift` | `TranscriptSaid`: whether what was taken from a conversation (`InHand`) still stands in its messages, by exact block offsets for a phone selection, otherwise by the letters and digits they print and are written with, line by line, so a mark, a bullet or a space never decides it; one judgment for the window that holds it and the body that sends it |

public enum TranscriptSaid {
    public static func selection(_ held: InHand, in row: some TranscriptRow, face: TranscriptRowFace) -> InHand? {
        guard let start = held.start, let end = held.end, let words = held.words, words.contains(where: { !$0.isWhitespace }) else { return nil }
        let phone = (UUID(uuidString: row.id) ?? TranscriptMessageID.derived(row.id)).uuidString
        func original(_ place: InHand.Place) -> InHand.Place? {
            guard place.block.hasPrefix(phone + "#"), let index = Int(place.block.dropFirst(phone.count + 1)), index >= 0 else { return nil }
            return .init(block: TranscriptBlockID.words(row.id, index), offset: place.offset)
        }
        let blocks = TranscriptBuilder.rowBlocks(row, face: face, slots: [], live: nil, prepared: nil)
        guard let from = original(start), let to = original(end),
              let first = blocks.firstIndex(where: { $0.id == from.block }),
              let last = blocks.lastIndex(where: { $0.id == to.block }), first <= last else { return nil }
        var text = ""
        for block in blocks[first...last] {
            guard block.isAnswerText, let string = printed(block) else { return nil }
            let lower = block.id == from.block ? from.offset : 0
            let upper = block.id == to.block ? to.offset : string.length
            guard lower >= 0, lower < upper, upper <= string.length else { return nil }
            text += block.separator(after: text.isEmpty ? nil : row.id) + block.copyText(string, NSRange(location: lower, length: upper - lower))
        }
        let checked = InHand(.words, line: InHand.line(text), message: row.id, start: from, end: to, words: text, session: held.session)
        return checked.words == words && checked.cut == held.cut ? checked : nil
    }

    private static func printed(_ block: TranscriptBlock) -> NSString? {
        guard let body = TranscriptFindText(block)?.pieces.first?.text else { return nil }
        if case .listItem(let marker, _, _) = block.kind { return ("\t" + marker + "\t" + body) as NSString }
        return body as NSString
    }

    public static func copyAnswer(_ row: ChatMessageRecord) -> String? {
        var text = ""
        for block in TranscriptBuilder.rowBlocks(row, face: row.face ?? .plain(row), slots: [], live: nil, prepared: nil) {
            let part: String
            if case .attachment = block.kind { part = block.source }
            else if let string = printed(block) { part = block.copyText(string, NSRange(location: 0, length: string.length)) }
            else { continue }
            if !part.isEmpty { text += block.separator(after: text.isEmpty ? nil : row.id) + part }
        }
        return text.isEmpty ? nil : text
    }

    public static func crossing(_ held: InHand, in row: some TranscriptRow, face: TranscriptRowFace) -> InHand? {
        guard let point = held.crossing, let start = held.start, start.offset == 0,
              row.role == "assistant", held.message == row.id,
              let edge = TranscriptBuilder.rowBlocks(row, face: face, slots: [], live: nil, prepared: nil)
                .first(where: { $0.id == start.block })?.answerEdge,
              var checked = edge.held(point, message: row.id, block: start.block) else { return nil }
        checked.words = edge.quote(point)
        return checked
    }

    public static func containsCell(_ held: InHand, in row: some TranscriptRow, face: TranscriptRowFace) -> Bool {
        guard let start = held.start else { return false }
        return TranscriptBuilder.rowBlocks(row, face: face, slots: [], live: nil, prepared: nil, spells: true).contains { block in
            guard block.id == start.block, case .attachment(.table(let table)) = block.kind else { return false }
            return table.row(of: held) == start.offset
        }
    }

    public static func text(of row: some TranscriptRow) -> String {
        text(of: TranscriptBuilder.rowBlocks(row, face: .plain(row), slots: [], live: nil, prepared: nil, spells: true)) + "\u{2029}" + row.content
    }

    public static func text(of blocks: [TranscriptBlock]) -> String {
        blocks.flatMap { block -> [String] in
            let words = TranscriptFindText(block)?.pieces.map(\.text).joined(separator: " ") ?? ""
            if case .listItem(let marker, _, _) = block.kind { return [marker + " " + words, block.source] }
            return [words, block.source]
        }.joined(separator: "\u{2029}")
    }

    public static func missing(_ held: InHand, from said: String) -> Bool { missing(held.words, of: held.kind, from: said) }

    public static func missing(_ words: String?, of kind: InHand.Kind, from said: String) -> Bool {
        guard let words, [.words, .message, .row, .code].contains(kind) else { return false }
        let paragraphs = said.split(separator: "\u{2029}").map { letters($0) }
        return words.split(whereSeparator: { kind == .row ? $0.isWhitespace : $0.isNewline }).map { letters($0) }.contains { line in
            !line.isEmpty && !paragraphs.contains { $0.contains(line) }
        }
    }

    private static func letters(_ text: Substring) -> String {
        var letters = String.UnicodeScalarView()
        for scalar in text.unicodeScalars where CharacterSet.alphanumerics.contains(scalar) { letters.append(scalar) }
        return String(letters)
    }
}
