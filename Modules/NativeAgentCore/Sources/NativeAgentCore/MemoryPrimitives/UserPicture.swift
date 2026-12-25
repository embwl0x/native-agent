import Foundation
// Blueprint: | `UserPicture.swift` | Authored USER text, earlier section marks and the one bounded selection of standing facts |

public struct UserPicture: Sendable, Equatable {
    public static let preambleStartMarker = "<!-- USER_PREAMBLE_START -->"
    public static let preambleEndMarker = "<!-- USER_PREAMBLE_END -->"
    public static let bodyStartMarker = "<!-- USER_MD_AUTOGEN_START -->"
    public static let bodyEndMarker = "<!-- USER_MD_AUTOGEN_END -->"

    public static let recallFloorRows = 5
    public static let recallFloorRowCharacters = 1_200
    public static let recallFloorCharacters = recallFloorRows * recallFloorRowCharacters
    public static let promptByteCap = recallFloorCharacters

    package struct Fact: Sendable, Equatable {
        package let id: String
        package let text: String
        package init(id: String, text: String) {
            self.id = id
            self.text = text
        }
    }

    package let authored: String
    package let preamble: String
    package let carried: [Fact]
    package let omitted: [Fact]
    package var ids: Set<String> { Set(carried.map(\.id)) }
    private var bullets: String { carried.map { "- " + $0.text }.joined(separator: "\n\n") }
    package var prompt: String { [preamble, bullets].filter { !$0.isEmpty }.joined(separator: "\n\n") }
    package var section: String { carried.isEmpty ? "" : "# USER\n" + bullets }
    package var document: String { [authored, bullets].filter { !$0.isEmpty }.joined(separator: "\n\n") }
    package var page: String {
        var parts = [authored]
        if !carried.isEmpty { parts += ["## What I carry into Mac chat", bullets] }
        if !omitted.isEmpty {
            parts.append("## What didn’t fit")
            parts += omitted.map { "- " + $0.text }
        }
        return parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    package init(document: String, pins: [Fact] = []) {
        let text = Self.authoredText(document)
        authored = text
        var remaining = Self.promptByteCap - "# USER\n".utf8.count
        var start = ""
        for character in text {
            let size = String(character).utf8.count
            guard size <= remaining else { break }
            start.append(character)
            remaining -= size
        }
        preamble = start
        var kept: [Fact] = [], outside: [Fact] = []
        for pin in pins {
            let size = (start.isEmpty && kept.isEmpty ? 0 : 2) + 2 + pin.text.utf8.count
            if size <= remaining {
                kept.append(pin)
                remaining -= size
            } else { outside.append(pin) }
        }
        carried = kept
        omitted = outside
    }

    private enum LayoutError: Error { case overlap, invalidMarkers }

    package static func authoredText(_ document: String) -> String {
        guard let layout = try? documentLayout(document) else {
            return arrived(document).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var text = document
        if let range = layout.generatedBody { text.removeSubrange(range) }
        return text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .filter { $0 != preambleStartMarker && $0 != preambleEndMarker }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    package static func documentLayout(_ document: String) throws -> (generatedBody: Range<String.Index>?, authored: Bool) {
        let lineBreak: (Character) -> Bool = { $0 == "\n" || $0 == "\r\n" }
        let contents = document.first == "\u{FEFF}" ? document.dropFirst() : document[...]
        let lines = contents.split(whereSeparator: lineBreak)
        let body = try section(in: lines, start: bodyStartMarker, end: bodyEndMarker)
        let preamble = try section(in: lines, start: preambleStartMarker, end: preambleEndMarker)
        guard let body else { return (nil, true) }
        if let preamble, body.overlaps(preamble) {
            throw LayoutError.overlap
        }
        let authored = lines.contains { line in
            !body.contains(line.startIndex) && line != preambleStartMarker && line != preambleEndMarker
                && !line.allSatisfy(\.isWhitespace)
        }
        return (body, authored)
    }

    package static func arrived(_ document: String) -> String {
        guard (try? documentLayout(document)) == nil else { return document }
        let marks = [preambleStartMarker, preambleEndMarker, bodyStartMarker, bodyEndMarker]
        let byteOrder = document.first == "\u{FEFF}" ? "\u{FEFF}" : ""
        var kept = byteOrder
        var line = ""
        func take() {
            var words = Substring(line)
            if words.last == "\n" || words.last == "\r\n" { words.removeLast() }
            if words.last == "\r" { words.removeLast() }
            if words.first == "\u{FEFF}" { words.removeFirst() }
            if !marks.contains(String(words)) { kept += line }
            line = ""
        }
        for character in document.dropFirst(byteOrder.count) {
            line.append(character)
            if character == "\n" || character == "\r\n" { take() }
        }
        take()
        return kept
    }

    private static func section(in lines: [Substring], start: String, end: String) throws -> Range<String.Index>? {
        let starts = lines.filter { $0 == start }
        let ends = lines.filter { $0 == end }
        if starts.isEmpty && ends.isEmpty { return nil }
        guard starts.count == 1, ends.count == 1, let opening = starts.first, let closing = ends.first,
              opening.endIndex <= closing.startIndex else {
            throw LayoutError.invalidMarkers
        }
        return opening.startIndex..<closing.endIndex
    }
}
