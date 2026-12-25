import Foundation
// Blueprint: | `TranscriptPlace.swift` | `TranscriptPlace`: where a shown thing stands in a reply's words, counted in the letters and digits of the words as shown so marks and spacing never move it: after the paragraph that holds the last word said before it, between the drawn pieces or between the paragraphs of the raw text a messaging door or an export carries |

public enum TranscriptPlace {
    public enum Passage: Equatable, Sendable {
        case words(String)
        case thing(Int)
    }

    public static func passages(_ text: String, places: [Int?]) -> [Passage] {
        let words = text.contains { !$0.isWhitespace } ? [Passage.words(text)] : []
        guard places.contains(where: { $0 != nil }) else { return words + places.indices.map(Passage.thing) }
        let pieces = paragraphs(text)
        let standing = Dictionary(grouping: places.indices) { places[$0].map { edge(of: $0, in: pieces) } ?? pieces.count }
        var out: [Passage] = []
        var said: [String] = []
        for edge in 0...pieces.count {
            if let things = standing[edge] {
                if !said.isEmpty { out.append(.words(said.joined(separator: "\n\n"))) }
                said = []
                out += things.map(Passage.thing)
            }
            if edge < pieces.count { said.append(pieces[edge]) }
        }
        if !said.isEmpty { out.append(.words(said.joined(separator: "\n\n"))) }
        return out
    }

    public static func written(_ text: String) -> Int {
        TurnSecretRedactor.redactText(ChatRichContentParser.visibleText(TranscriptGrouping.readableText(text)))
            .count { $0.isLetter || $0.isNumber }
    }

    public static func edge(of place: Int, in passages: [String]) -> Int {
        var before = 0
        for (edge, passage) in passages.enumerated() {
            if before >= place { return edge }
            before += written(passage)
        }
        return passages.count
    }

    private static func paragraphs(_ text: String) -> [String] {
        var out: [String] = []
        var open: [Substring] = []
        var fence: Int?
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let ticks = trimmed.prefix { $0 == "`" }.count
            if let opened = fence {
                if ticks >= opened, trimmed.count == ticks { fence = nil }
            } else if ticks >= 3, !trimmed.dropFirst(ticks).contains("`") {
                fence = ticks
            } else if trimmed.isEmpty, !open.isEmpty {
                out.append(open.joined(separator: "\n"))
                open = []
                continue
            }
            if !(trimmed.isEmpty && open.isEmpty) { open.append(line) }
        }
        if !open.isEmpty { out.append(open.joined(separator: "\n")) }
        return out
    }
}
