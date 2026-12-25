import Foundation
// Blueprint: | `TextPassages.swift` | A text cut at its blank lines into passages that join back to it exactly, each also as its exact words and the line ends after them, and the name one passage's words go by |

public enum TextPassages {
    public static func of(_ text: String) -> [String] {
        var blocks: [String] = []
        var block = ""
        var line = ""
        var hasWords = false
        var inGap = false
        func take(_ line: String) {
            let blank = line.allSatisfy(\.isWhitespace)
            if !blank, hasWords, inGap {
                blocks.append(block)
                block = ""
                hasWords = false
                inGap = false
            }
            block += line
            if blank { inGap = hasWords } else { hasWords = true }
        }
        for character in text {
            line.append(character)
            if character.isNewline {
                take(line)
                line = ""
            }
        }
        if !line.isEmpty { take(line) }
        if !block.isEmpty { blocks.append(block) }
        return blocks
    }

    public struct Passage: Equatable, Sendable {
        public let words: String
        public let ends: String
        public init(words: String, ends: String) { self.words = words; self.ends = ends }
    }

    public static func passages(_ text: String) -> [Passage] {
        of(text).map { block in
            guard let last = block.lastIndex(where: { !$0.isWhitespace }) else { return Passage(words: "", ends: block) }
            let end = block[last...].firstIndex(where: \.isNewline) ?? block.endIndex
            return Passage(words: String(block[..<end]), ends: String(block[end...]))
        }
    }

    public static func name(_ passage: String) -> String {
        String(StableHash.fnv1a64(passage.trimmingCharacters(in: .whitespacesAndNewlines)), radix: 16)
    }
}
