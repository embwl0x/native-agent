import Foundation
import NativeAgentShared
// Blueprint: | `PieceWords.swift` | A document's words split into the parts a person would point at (a heading, a paragraph, a list line, a line to cross off, a fenced block) with every space and line end between them kept, so one part is rewritten and the rest stays as it was typed |

struct PieceWords {
    struct Part: Equatable {
        var text: String
        var end: String

        private static func mark(_ text: String) -> (lead: String, crossed: Bool, words: String)? {
            let bullet = text.drop(while: { $0 == " " || $0 == "\t" })
            guard ["- ", "* ", "+ "].contains(where: bullet.hasPrefix) else { return nil }
            let box = bullet.dropFirst(2)
            guard let crossed = ["[ ] ": false, "[x] ": true, "[X] ": true][String(box.prefix(4))] else { return nil }
            return (String(text[..<box.startIndex]), crossed, String(box.dropFirst(4)))
        }

        var element: BoardDocument.Element {
            guard let mark = Self.mark(text) else { return .init(["type": .string("paragraph"), "text": .string(text)]) }
            var fields: [String: PartFace.Value] = ["type": .string("mark"), "text": .string(mark.words)]
            if mark.crossed { fields["crossed"] = .bool(true) }
            return .init(fields)
        }

        mutating func leave(roomFor next: Part) {
            let together = PieceWords.opensItem(text.trimmingCharacters(in: .whitespaces)) && PieceWords.opensItem(next.text.trimmingCharacters(in: .whitespaces))
            while end.filter(\.isNewline).count < (together ? 1 : 2) { end += "\n" }
        }

        init(text: String, end: String) { self.text = text; self.end = end }

        init(element: BoardDocument.Element) {
            self.init(text: Self.said(element, lead: "- "), end: "\n")
        }

        func rewritten(as element: BoardDocument.Element) -> Part {
            Part(text: Self.said(element, lead: Self.mark(text)?.lead ?? "- "), end: end)
        }

        private static func said(_ element: BoardDocument.Element, lead: String) -> String {
            let words = element.string("text") ?? ""
            return element.type == "mark" ? lead + (element.fields["crossed"] == .bool(true) ? "[x] " : "[ ] ") + words : words
        }
    }

    let lead: String
    var parts: [Part]

    init(lead: String, parts: [Part]) { self.lead = lead; self.parts = parts }

    init(_ text: String) {
        var lead = "", parts: [Part] = [], open = false, fence: String?
        var at = text.startIndex
        while at < text.endIndex {
            let stop = text[at...].firstIndex(where: \.isNewline) ?? text.endIndex
            let after = stop < text.endIndex ? text.index(after: stop) : stop
            let line = String(text[at..<stop]), end = String(text[stop..<after]), bare = line.trimmingCharacters(in: .whitespaces)
            at = after
            if let closing = fence {
                parts[parts.count - 1].text += parts[parts.count - 1].end + line
                parts[parts.count - 1].end = end
                if bare.hasPrefix(closing) { (fence, open) = (nil, false) }
                continue
            }
            if bare.isEmpty {
                if parts.isEmpty { lead += line + end } else { parts[parts.count - 1].end += line + end }
                open = false
                continue
            }
            let mark = ["```", "~~~"].first(where: bare.hasPrefix)
            let heading = bare.hasPrefix("#"), item = Self.opensItem(bare)
            if open, mark == nil, !heading, !item {
                parts[parts.count - 1].text += parts[parts.count - 1].end + line
                parts[parts.count - 1].end = end
            } else { parts.append(Part(text: line, end: end)) }
            open = !heading
            fence = mark
        }
        self.init(lead: lead, parts: parts)
    }

    static func opensItem(_ line: String) -> Bool {
        if ["- ", "* ", "+ "].contains(where: line.hasPrefix) { return true }
        let digits = line.prefix(while: \.isNumber)
        return !digits.isEmpty && digits.count <= 4 && [". ", ") "].contains(where: line.dropFirst(digits.count).hasPrefix)
    }

    var text: String {
        var written = lead
        for part in parts { written += part.text + part.end }
        return written
    }
}
