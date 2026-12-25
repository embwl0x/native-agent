import Foundation
// Blueprint: | `OpenWords.swift` | `OpenWords`: words of a reply that stand for something still open, marked in the paragraph that says them, once, by the letters and the signs that change what they say, never on a link, which keeps its own address, with the thing they stand for beneath them until it is pressed |

public struct OpenWords: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public var link: String
    public var title: String
    public var quote: String
    public var stands: String
    public var waits: Bool

    public init(id: String, link: String, title: String, quote: String, stands: String, waits: Bool) {
        (self.id, self.link, self.title, self.quote, self.stands, self.waits) = (id, link, title, quote, stands, waits)
    }

    public struct Mark: Codable, Hashable, Sendable, Identifiable {
        public let id: String
        public var link: String
        public var says: String
        public var waits: Bool
    }

    public static func marks(in block: TranscriptBlock) -> [Mark] {
        var seen: Set<String> = []
        return (block.runs ?? []).compactMap(\.open).filter { seen.insert($0.id).inserted }
    }

    public static func says(_ quote: String, _ text: String) -> Bool {
        let characters = Array(text)
        return spoken(quote).contains { place(of: $0, in: characters) != nil }
    }

    static func marked(_ blocks: [TranscriptBlock], with words: [OpenWords]) -> [TranscriptBlock] {
        guard !words.isEmpty else { return blocks }
        var blocks = blocks, beneath: [String: [TranscriptBlock]] = [:]
        for open in words {
            guard let (position, runs) = place(open, in: blocks) else { continue }
            blocks[position].runs = runs
            let block = blocks[position], id = TranscriptBlockID.open(block.messageID, open.id)
            beneath[block.id, default: []].append(TranscriptBlock(id: id, messageID: block.messageID, role: block.role,
                kind: .attachment(.open(messageID: block.messageID, id: open.id)), source: "", lead: .detail, foldGroup: id))
        }
        return beneath.isEmpty ? blocks : blocks.flatMap { [$0] + (beneath[$0.id] ?? []) }
    }

    private static func place(_ open: OpenWords, in blocks: [TranscriptBlock]) -> (position: Int, runs: [TranscriptRun])? {
        let mark = Mark(id: open.id, link: open.link, says: open.title + " · " + open.stands, waits: open.waits)
        for quote in spoken(open.quote) {
            for position in blocks.indices {
                if let said = blocks[position].runs, let runs = marked(said, saying: quote, as: mark) { return (position, runs) }
            }
        }
        return nil
    }

    private static func spoken(_ quote: String) -> [String] {
        [quote] + quote.split(whereSeparator: \.isNewline).map(String.init)
    }

    private static func place(of quote: String, in characters: [Character]) -> Range<Int>? {
        let needle = signs(in: Array(quote)).map(\.sign), printed = signs(in: characters)
        guard !needle.isEmpty, printed.count >= needle.count else { return nil }
        for start in 0...(printed.count - needle.count) where needle.indices.allSatisfy({ printed[start + $0].sign == needle[$0] }) {
            let begins = printed[start].at, next = start + needle.count
            var ends = printed[next - 1].at + 1
            guard start == 0 || printed[start - 1].at != begins - 1,
                  next == printed.count || printed[next].at != ends || printed[next].sign == "?" else { continue }
            while ends < characters.count, ".!?…".contains(characters[ends]) { ends += 1 }
            return begins..<ends
        }
        return nil
    }

    private static func signs(in characters: [Character]) -> [(at: Int, sign: Character)] {
        var signs: [(at: Int, sign: Character)] = []
        for at in characters.indices {
            let own = characters[at]
            let sign: Character = switch own {
            case "\u{2018}", "\u{2019}": "'"
            case "\u{2013}", "\u{2212}": "-"
            default: own
            }
            let before = at > 0 ? characters[at - 1] : nil, after = at + 1 < characters.count ? characters[at + 1] : nil
            let joins = before?.isWord == true && after?.isWord == true
            let counts: Bool = switch sign {
            case _ where sign.isWord: true
            case "-": joins || before?.isWord != true && (after?.isNumber == true || after?.isCurrencySymbol == true)
            case "#", ">": before?.isNewline == false
            case "?", "%", "‰", "°", "&", "@", "/", "§": true
            case ".", ",", ":", "'", "_", "*", "~", "|": joins
            default: sign.isCurrencySymbol || sign.isMathSymbol
            }
            if counts { signs.append((at: at, sign: sign)) }
        }
        return signs
    }

    private static func marked(_ runs: [TranscriptRun], saying quote: String, as mark: Mark) -> [TranscriptRun]? {
        let characters = runs.flatMap { Array($0.text) }
        guard let range = place(of: quote, in: characters) else { return nil }
        var out: [TranscriptRun] = [], from = 0
        for run in runs {
            let count = run.text.count, cut = range.clamped(to: from..<(from + count))
            defer { from += count }
            guard !cut.isEmpty else { out.append(run); continue }
            guard run.open == nil else { return nil }
            guard run.link == nil else { out.append(run); continue }
            for (part, inside) in [(from..<cut.lowerBound, false), (cut, true), (cut.upperBound..<(from + count), false)] where !part.isEmpty {
                var piece = run
                piece.text = String(characters[part])
                if inside { piece.open = mark }
                out.append(piece)
            }
        }
        return out.contains { run in run.open == mark && run.text.contains(where: \.isWord) } ? out : nil
    }
}

private extension Character {
    var isWord: Bool { isLetter || isNumber }
}

private extension TranscriptBlock {
    var runs: [TranscriptRun]? {
        get {
            switch kind {
            case .reply(let runs, _), .heading(let runs), .quote(let runs), .listItem(_, _, let runs): runs
            default: nil
            }
        }
        set {
            guard let newValue else { return }
            switch kind {
            case .reply(_, let ink): kind = .reply(runs: newValue, ink: ink)
            case .heading: kind = .heading(runs: newValue)
            case .quote: kind = .quote(runs: newValue)
            case .listItem(let marker, let depth, _): kind = .listItem(marker: marker, depth: depth, runs: newValue)
            default: break
            }
        }
    }
}
