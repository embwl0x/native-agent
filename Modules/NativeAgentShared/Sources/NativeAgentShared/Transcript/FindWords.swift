import Foundation
// Blueprint: | `FindWords.swift` | `FindWords`: words the user looks for and the one spelling a conversation, the palette and the sidebar are matched in: case, character width and optional marks ignored, decimal digits alike across scripts, straight and curly quotes alike, a line break or a hard space the same as a space, each match kept at its place in the text as written |

public struct FindWords: Equatable, Sendable {
    private let words: String

    public init?(_ typed: String) {
        let words = Self.spelling(typed).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return nil }
        self.words = words
    }

    public func narrows(_ wider: FindWords) -> Bool { wider.first(in: words) != nil }

    public func first(in text: String) -> NSRange? {
        var result: NSRange?
        matches(in: text) { result = $0; return false }
        return result
    }

    public func ranges(in text: String) -> [NSRange] {
        var ranges: [NSRange] = []
        each(in: text) { ranges.append($0) }
        return ranges
    }

    func each(in text: String, _ visit: (NSRange) -> Void) {
        matches(in: text) { visit($0); return true }
    }

    private func matches(in text: String, _ visit: (NSRange) -> Bool) {
        var removed: [Int] = []
        let plain = Self.spelling(text) { removed.append($0) } as NSString
        var start = 0, skipped = 0
        while start < plain.length {
            let rest = NSRange(location: start, length: plain.length - start)
            let found = plain.range(of: words, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], range: rest)
            guard found.location != NSNotFound, found.length > 0 else { break }
            while skipped < removed.count, removed[skipped] <= found.location { skipped += 1 }
            let from = found.location + skipped
            start = found.upperBound
            while skipped < removed.count, removed[skipped] <= start { skipped += 1 }
            guard visit(NSRange(location: from, length: start + skipped - from)) else { break }
        }
    }

    static func spelling(_ text: String, removed: (Int) -> Void = { _ in }) -> String {
        guard text.utf8.contains(where: { $0 >= 128 || $0 == 10 || $0 == 13 }) else { return text }
        var out = String.UnicodeScalarView()
        var offset = 0
        for scalar in text.unicodeScalars {
            let value: Unicode.Scalar
            switch scalar.value {
            case 0x2018, 0x2019: value = "'"
            case 0x201C, 0x201D: value = "\""
            case 0x0A, 0x0D, 0x85, 0xA0, 0x2028, 0x2029, 0x202F, 0x3000: value = " "
            default:
                if !scalar.isASCII, scalar.properties.generalCategory == .nonspacingMark, scalar.properties.isDiacritic {
                    for _ in scalar.utf16 { removed(offset) }
                    continue
                }
                value = scalar.decimalDigit
            }
            out.append(value)
            offset += value.utf16.count
            if scalar.utf16.count > value.utf16.count { removed(offset) }
        }
        return String(out)
    }
}
