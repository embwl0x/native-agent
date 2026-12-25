import Foundation
// Blueprint: | `SentenceEnd.swift` | Sentence endings for joined lines and previews, including stops inside quotes or brackets and sentences written without spaces |

public enum SentenceEnd {
    private static func closes(_ character: Character) -> Bool {
        if character.isASCII { return "\"')]*_`".contains(character) }
        guard let properties = character.unicodeScalars.first?.properties else { return false }
        return properties.generalCategory == .closePunctuation || properties.generalCategory == .finalPunctuation
    }

    private static func stops(_ character: Character) -> Bool {
        character == "…" || character.unicodeScalars.first?.properties.isSentenceTerminal == true
    }

    public static func boundary(in head: Substring, first: Bool = false) -> String.Index? {
        let text = head.base
        var end: String.Index?
        for index in head.indices where stops(head[index]) {
            var after = text.index(after: index)
            while after < text.endIndex, closes(text[after]) { after = text.index(after: after) }
            guard after <= head.endIndex, after == text.endIndex || text[after].isWhitespace || !text[index].isASCII else { continue }
            end = after
            if first { break }
        }
        return end
    }

    public static func of(_ words: String) -> String {
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = text.last(where: { !closes($0) }), !stops(last),
              last.unicodeScalars.first?.properties.isTerminalPunctuation != true, !"—–".contains(last) else { return text }
        return text + "."
    }

    public static func joined(_ parts: [String?]) -> String {
        parts.compactMap { $0.map(of) }.filter { !$0.isEmpty }.joined(separator: " ")
    }
}
