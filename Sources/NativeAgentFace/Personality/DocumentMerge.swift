import Foundation
import NativeAgentShared
// Blueprint: | `DocumentMerge.swift` | A document the user edited while its saved version changed, read passage by passage against what they began from (`DocumentAlignment`): a passage one side changed, added or took out stands as that side has it with nothing asked, and one both changed is a choice; a choice belongs to the passage it is about, so it is kept when the saved side moves again and asks to be looked at once more |

struct DocumentMerge: Equatable, Sendable {
    struct Change: Equatable, Sendable, Identifiable {
        let id: String
        let before: String
        let yours: String
        let saved: String
        fileprivate let ends: String
    }

    enum Pick: Equatable, Sendable { case yours, saved, own(String) }

    struct Choices: Equatable, Sendable {
        private struct Made: Equatable, Sendable {
            var pick: Pick
            var over: String
        }
        private var made: [String: Made] = [:]

        func pick(_ change: Change) -> Pick? { made[change.id]?.pick }
        func settled(_ change: Change) -> Bool { made[change.id]?.over == change.saved }
        mutating func choose(_ pick: Pick, for change: Change) { made[change.id] = Made(pick: pick, over: change.saved) }
        mutating func write(_ words: String, for change: Change) { made[change.id]?.pick = .own(words) }

        static func key(_ document: String) -> String { "persona.merge." + document }
    }

    private enum Piece: Equatable, Sendable { case stands(TextPassages.Passage), change(Change) }
    private let pieces: [Piece]
    let changes: [Change]

    init(before: String, yours: String, saved: String) {
        let base = TextPassages.passages(before)
        let mine = DocumentAlignment(of: TextPassages.passages(yours), to: base), theirs = DocumentAlignment(of: TextPassages.passages(saved), to: base)
        var pieces: [Piece] = [], seen: [String: Int] = [:]
        for at in 0...base.count {
            let came = theirs.added[at]
            pieces += (came + mine.added[at].filter { mine in !came.contains { $0.words == mine.words } }).map(Piece.stands)
            guard at < base.count else { break }
            let was = base[at], my = mine.kept[at], their = theirs.kept[at]
            let ends = my.flatMap { $0.ends == was.ends ? nil : $0.ends } ?? their?.ends ?? was.ends
            let count = seen[was.words, default: 0]
            seen[was.words] = count + 1
            if my?.words == their?.words || their?.words == was.words {
                if let my { pieces.append(.stands(.init(words: my.words, ends: ends))) }
            } else if my?.words == was.words {
                if let their { pieces.append(.stands(.init(words: their.words, ends: ends))) }
            } else {
                pieces.append(.change(.init(id: "\(count):" + was.words, before: was.words, yours: my?.words ?? "", saved: their?.words ?? "", ends: ends)))
            }
        }
        self.pieces = pieces
        changes = pieces.compactMap { if case .change(let change) = $0 { change } else { nil } }
    }

    func text(_ pick: (Change) -> Pick?) -> String? {
        var text = ""
        for piece in pieces {
            let next: TextPassages.Passage
            switch piece {
            case .stands(let passage): next = passage
            case .change(let change):
                switch pick(change) {
                case .yours?: next = .init(words: change.yours, ends: change.ends)
                case .saved?: next = .init(words: change.saved, ends: change.ends)
                case .own(let words)?: next = .init(words: words, ends: change.ends)
                case nil: return nil
                }
            }
            guard !next.words.isEmpty else { continue }
            if !text.isEmpty {
                let breaks = text.reversed().prefix(while: \.isWhitespace).filter(\.isNewline).count
                text += String(repeating: "\n", count: max(0, 2 - breaks))
            }
            text += next.words + next.ends
        }
        return text
    }
}
