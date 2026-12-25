import Foundation
import NaturalLanguage
// Blueprint: | `TextBoundary.swift` | How to split search terms, where to shorten a line at a word and whether adjacent writing needs a space, using the system word breaker and Unicode line break classes |

public enum TextBoundary {
    public static func searchTerms(_ text: String) -> [String] {
        lazy var breaker = NLTokenizer(unit: .word)
        return text.split(whereSeparator: \.isWhitespace).flatMap { run -> [String] in
            let word = String(run)
            guard word.utf8.contains(where: { $0 >= 0x80 }), word.allSatisfy({ $0.isLetter || $0.isNumber }) else { return [word] }
            return parted(word, by: breaker)
        }
    }

    public static func parted(_ run: String, by breaker: NLTokenizer) -> [String] {
        guard run.utf8.contains(where: { $0 >= 0x80 }) else { return [run] }
        breaker.string = run
        var words: [String] = [], start = run.startIndex
        breaker.enumerateTokens(in: run.startIndex..<run.endIndex) { token, _ in
            let cut = token.lowerBound
            if cut > start, !(run[cut].isASCII && run[run.index(before: cut)].isASCII) {
                words.append(String(run[start..<cut]))
                start = cut
            }
            return true
        }
        return words + [String(run[start...])]
    }

    public static func words(_ head: Substring, requireWhole: Bool = false) -> Substring {
        let text = head.base, end = head.endIndex
        guard let last = head.last, end < text.endIndex, !last.isWhitespace, !text[end].isWhitespace else { return head }
        let indivisible = requireWhole ? head.prefix(0) : head
        if text[end].isASCII {
            guard let edge = head.lastIndex(where: { $0.isWhitespace || !$0.isASCII }) else { return indivisible }
            if head[edge].isWhitespace { return edge == head.startIndex ? indivisible : head[..<edge] }
        }
        let breaker = NLTokenizer(unit: .word)
        breaker.string = text
        let word = breaker.tokenRange(at: end)
        guard word.contains(end), word.lowerBound < end else { return head }
        return word.lowerBound > head.startIndex ? head[..<word.lowerBound] : indivisible
    }

    public static func space(_ left: Character?, _ right: Character?) -> String {
        guard let left, let right, !left.isWhitespace, !right.isWhitespace,
              !unspaced(left), !unspaced(right) else { return "" }
        return " "
    }

    public static func unspaced(_ character: Character) -> Bool {
        guard !character.isASCII else { return false }
        if character.isPunctuation {
            return String(character).range(of: #"[\p{ea=W}\p{ea=F}\p{ea=H}]"#, options: .regularExpression) != nil
        }
        return character.isLetter && String(character).range(of: #"[\p{lb=ID}\p{lb=CJ}\p{lb=SA}\p{lb=NS}]"#, options: .regularExpression) != nil
    }
}
