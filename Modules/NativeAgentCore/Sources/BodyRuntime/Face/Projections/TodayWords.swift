import Foundation
import NativeAgentShared
// Blueprint: | `TodayWords.swift` | Text as one line: markup out, and separate lines each ending as a sentence unless the next one carries it on |

public enum TodayWords {
    public static func plain(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        text = unlinked(text)
        var said = "", ended = false
        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            var stands = ended, heading = false
            while let first = line.first, first == "#" || first == ">" {
                stands = stands || first == "#"
                heading = heading || first == "#"
                line.removeFirst()
                line = line.trimmingCharacters(in: .whitespaces)
            }
            for bullet in ["- ", "* ", "+ "] where line.hasPrefix(bullet) {
                line.removeFirst(bullet.count)
                stands = true
            }
            line.removeAll { $0 == "*" || $0 == "`" || $0 == "\\" }
            line = line.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { ended = !said.isEmpty; continue }
            if !said.isEmpty {
                let space = TextBoundary.space(said.last, line.first)
                if !space.isEmpty && (stands || line.first?.isLowercase == false) { said = SentenceEnd.of(said) }
                said += stands ? " " : space
            }
            said += line
            ended = heading
        }
        return said
    }

    private static func unlinked(_ text: String) -> String {
        var out = ""
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "[") {
            let head = rest[rest.startIndex..<open]
            let after = rest.index(after: open)
            guard let close = rest[after...].firstIndex(of: "]"),
                  rest.index(after: close) < rest.endIndex,
                  rest[rest.index(after: close)] == "(",
                  let paren = rest[rest.index(after: close)...].firstIndex(of: ")")
            else {
                out += head + "["
                rest = rest[after...]
                continue
            }
            out += head + rest[after..<close]
            rest = rest[rest.index(after: paren)...]
        }
        return out + rest
    }

    public static func bounded(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let window = text.prefix(limit)
        if let end = SentenceEnd.boundary(in: window), window.distance(from: window.startIndex, to: end) > limit / 2 {
            return String(window[..<end])
        }
        return TextBoundary.words(window).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    static func once(_ words: String, beside title: String) -> String {
        guard let colon = words.range(of: ": ") else { return words }
        let cut = CharacterSet(charactersIn: "… .")
        let rest = words[colon.upperBound...].trimmingCharacters(in: cut), title = title.trimmingCharacters(in: cut)
        guard !rest.isEmpty, !title.isEmpty, title.hasPrefix(rest) || rest.hasPrefix(title) else { return words }
        return words[..<colon.lowerBound] + "."
    }

    public static func line(_ text: String, limit: Int = 180) -> String {
        bounded(plain(text), limit: limit)
    }

    static func spoken(_ text: String, limit: Int) -> String {
        var kept: [Substring] = []
        var cut = false
        for word in plain(text).split(separator: " ") {
            let bare = word.trimmingCharacters(in: CharacterSet(charactersIn: "()[]{}<>\"'“”‘’.,;:!?"))
            let handle = bare.range(of: "_[0-9A-Fa-f-]{8,}", options: .regularExpression) != nil
            if isPath(bare) || handle || (bare.contains(where: \.isHexDigit) && withoutIDs(bare).isEmpty) {
                if kept.isEmpty { continue }
                cut = true
                break
            }
            kept.append(word)
        }
        var head = kept.joined(separator: " ")
        while let last = head.last, " :;,([{\"'“‘–—-".contains(last) { head.removeLast() }
        let short = bounded(head, limit: limit)
        return cut && short == head && !head.isEmpty ? head + "…" : short
    }

    private static func isPath(_ word: String) -> Bool {
        let slashes = word.filter { $0 == "/" }.count
        guard slashes > 0, word.count > 1 else { return false }
        if word.hasPrefix("/") || word.hasPrefix("~/") || slashes > 1 { return true }
        guard let name = word.split(separator: "/").last, let dot = name.lastIndex(of: ".") else { return false }
        let ext = name[name.index(after: dot)...]
        return !ext.isEmpty && ext.count <= 8 && ext.allSatisfy { $0.isLetter || $0.isNumber }
    }

    public static func withoutIDs(_ text: String) -> String {
        var run = 0
        let named = text.utf8.contains { byte in
            let hex = switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "A")...UInt8(ascii: "F"), UInt8(ascii: "a")...UInt8(ascii: "f"): true
            default: false
            }
            run = hex ? run + 1 : 0
            return run == 8
        }
        var out = !named ? text : text
            .replacing(/[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}/, with: "")
            .replacing(/\b[A-Za-z]+[-_][0-9A-Fa-f]{8,}\b/, with: "")
            .replacing(/\b(?=[0-9A-Fa-f]*[0-9])[0-9A-Fa-f]{12,}\b/, with: "")
        out = out.replacing(/\(\s*\)/, with: "").replacing(/\s{2,}/, with: " ")
        out = out.trimmingCharacters(in: .whitespaces)
        while let last = out.last, ":·-".contains(last) {
            out = String(out.dropLast()).trimmingCharacters(in: .whitespaces)
        }
        return out
    }

    public static func firstSentence(_ text: String, limit: Int = 180) -> String {
        let stripped = plain(text)
        guard !stripped.isEmpty else { return "" }
        let end = SentenceEnd.boundary(in: stripped[...], first: true) ?? stripped.endIndex
        return bounded(String(stripped[..<end]), limit: limit)
    }

    public static func capitalizedFirst(_ text: String) -> String {
        guard let first = text.first else { return text }
        return String(first).uppercased() + text.dropFirst()
    }

}
