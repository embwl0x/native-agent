import AppKit
import Foundation
import NativeAgentShared
// Blueprint: | `DocumentWords.swift` | A document's words set as they read, in one typeface (Charter, code in Menlo): headings, lists, checkboxes, tables read as the chat reads them with each column's alignment, code, emphasis, links and its pictures where they stand, each at its own size or as wide as the page has room for; a picture that isn't there said by its name in its place |

struct DocumentWords {
    static let face = "Charter"
    static let codeFace = "Menlo"
    static let body: CGFloat = 11.5
    static let picture = NSAttributedString.Key("NativeAgentDocumentPicture")
    static let heading = NSAttributedString.Key("NativeAgentDocumentHeading")
    private static let cellsHeld = 50_000

    let pictures: [String: DocumentPicture]
    let room: CGSize

    func whole(_ text: String, markdown: Bool) throws -> NSAttributedString {
        let whole = NSMutableAttributedString(), parts = PieceWords(text).parts
        let cells = markdown ? parts.compactMap { Self.table(in: $0.text) }.reduce(0) { $0 + ($1.rows.count + 1) * $1.columnCount } : 0
        guard cells <= Self.cellsHeld else {
            throw MakeStudio.Refusal(reason: "table_too_large", message: """
                The tables in this document come to \(cells) cells, more than the \(Self.cellsHeld) I set on a page. Nothing was written.
                """)
        }
        for part in parts {
            whole.append(markdown ? set(part.text) : Self.line(NSAttributedString(string: part.text, attributes: Self.plain()), after: 8))
        }
        return whole
    }

    static func isFenced(_ part: String) -> Bool { ["```", "~~~"].contains(where: part.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix) }

    static func read(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }

    private static func font(_ size: CGFloat, bold: Bool = false, italic: Bool = false, code: Bool = false) -> NSFont {
        let base = NSFont(name: code ? codeFace : face, size: size) ?? .systemFont(ofSize: size)
        var traits: NSFontDescriptor.SymbolicTraits = []
        if bold { traits.insert(.bold) }
        if italic { traits.insert(.italic) }
        return traits.isEmpty ? base : NSFont(descriptor: base.fontDescriptor.withSymbolicTraits(traits), size: size) ?? base
    }

    private static func plain(_ size: CGFloat = body, bold: Bool = false) -> [NSAttributedString.Key: Any] {
        [.font: font(size, bold: bold), .foregroundColor: NSColor.black]
    }

    private static func line(_ words: NSAttributedString, before: CGFloat = 0, after: CGFloat = 4, indent: CGFloat = 0, hang: CGFloat = 0) -> NSAttributedString {
        let whole = NSMutableAttributedString(attributedString: words), style = NSMutableParagraphStyle()
        whole.append(NSAttributedString(string: "\n", attributes: plain()))
        style.paragraphSpacingBefore = before
        style.paragraphSpacing = after
        style.lineSpacing = 2.5
        style.firstLineHeadIndent = indent
        style.headIndent = indent + hang
        if hang > 0 { style.tabStops = [NSTextTab(textAlignment: .left, location: indent + hang)] }
        whole.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: whole.length))
        return whole
    }

    private func pictured(_ address: String, said: String, in room: CGSize) -> NSAttributedString {
        guard let picture = pictures[address] else {
            let name = said.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FFFC} ")).isEmpty ? (address.hasPrefix("data:") ? "" : address) : said
            return NSAttributedString(string: "[A picture that isn\u{2019}t here" + (name.isEmpty ? "" : ": " + name) + "]",
                                      attributes: [.font: Self.font(Self.body, italic: true), .foregroundColor: NSColor.gray])
        }
        let size = picture.fitted(in: room), stands = NSTextAttachment()
        stands.image = NSImage(cgImage: picture.image, size: size)
        stands.bounds = CGRect(origin: .zero, size: size)
        let whole = NSMutableAttributedString(attributedString: NSAttributedString(attachment: stands))
        whole.addAttributes([Self.picture: DocumentPicture.Placed(picture: picture, size: size, said: said.replacingOccurrences(of: "\u{FFFC}", with: "")),
                             .font: Self.font(Self.body)], range: NSRange(location: 0, length: whole.length))
        return whole
    }

    private func inline(_ text: String, size: CGFloat = Self.body, bold: Bool = false, italic: Bool = false, in room: CGSize? = nil) -> NSMutableAttributedString {
        let read = Self.read(text)
        let whole = NSMutableAttributedString()
        for run in read.runs {
            if let address = run.imageURL.map(DocumentPicture.address) {
                whole.append(pictured(address, said: String(read[run.range].characters), in: room ?? self.room))
                continue
            }
            let intent = run.inlinePresentationIntent ?? []
            var face = Self.plain()
            face[.font] = Self.font(size, bold: bold || intent.contains(.stronglyEmphasized), italic: italic || intent.contains(.emphasized), code: intent.contains(.code))
            if intent.contains(.strikethrough) { face[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link {
                face[.link] = link
                face[.foregroundColor] = NSColor(srgbRed: 0.1, green: 0.35, blue: 0.7, alpha: 1)
            }
            whole.append(NSAttributedString(string: String(read[run.range].characters), attributes: face))
        }
        return whole
    }

    private func set(_ part: String) -> NSAttributedString {
        let bare = part.trimmingCharacters(in: .whitespacesAndNewlines), lines = Self.lines(part)
        if Self.isFenced(part) {
            let inside = lines.dropFirst().dropLast(lines.count > 1 && bare.hasSuffix(String(bare.prefix(3))) ? 1 : 0)
            let whole = NSMutableAttributedString()
            for (index, said) in inside.enumerated() {
                var face = Self.plain()
                face[.font] = Self.font(10, code: true)
                whole.append(Self.line(NSAttributedString(string: said, attributes: face), after: index == inside.count - 1 ? 8 : 0, indent: 14))
            }
            return whole
        }
        let level = bare.prefix(while: { $0 == "#" }).count
        if (1...6).contains(level), bare.dropFirst(level).first == " " {
            let size: CGFloat = [22, 17, 14, 12.5, Self.body, Self.body][level - 1]
            let words = inline(bare.dropFirst(level).trimmingCharacters(in: .whitespaces), size: size, bold: true)
            words.addAttribute(Self.heading, value: level, range: NSRange(location: 0, length: words.length))
            return Self.line(words, before: level < 3 ? 12 : 8, after: 6)
        }
        if bare.count >= 3, let mark = bare.first, "-*_".contains(mark), bare.allSatisfy({ $0 == mark }) {
            return Self.line(NSAttributedString(string: String(repeating: "\u{2500}", count: 30), attributes: [.font: Self.font(8), .foregroundColor: NSColor.lightGray]), after: 8)
        }
        if let table = Self.table(in: part) { return set(table) }
        let quoted = lines.map { $0.trimmingCharacters(in: .whitespaces) }
        if quoted.allSatisfy({ $0.hasPrefix(">") }) {
            return Self.line(inline(quoted.map { $0.dropFirst().trimmingCharacters(in: .whitespaces) }.joined(separator: " "), italic: true), after: 8, indent: 18)
        }
        let said = lines.enumerated().map { index, text in
            index == 0 ? text : (lines[index - 1].hasSuffix("  ") ? "\u{2028}" : " ") + text.trimmingCharacters(in: .whitespaces)
        }.joined()
        let start = said.drop(while: { $0 == " " || $0 == "\t" })
        guard PieceWords.opensItem(String(start)) else { return Self.line(inline(said), after: 8) }
        let deep = CGFloat(said.prefix(while: { $0 == " " || $0 == "\t" }).reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }) / 2
        let digits = start.prefix(while: \.isNumber)
        var sign = digits.isEmpty ? "\u{2022}" : String(digits) + "."
        var rest = String(start.dropFirst(digits.isEmpty ? 2 : digits.count + 2))
        for (box, shown) in [("[ ] ", "\u{2610}"), ("[x] ", "\u{2611}"), ("[X] ", "\u{2611}")] where rest.hasPrefix(box) {
            sign = shown
            rest = String(rest.dropFirst(4))
        }
        let whole = NSMutableAttributedString(string: sign + "\t", attributes: Self.plain()), indent = 8 + deep * 14
        whole.append(inline(rest, in: CGSize(width: max(60, room.width - indent - 20), height: room.height)))
        return Self.line(whole, after: 3, indent: indent, hang: 20)
    }

    private static func lines(_ part: String) -> [String] { part.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init) }

    private static func table(in part: String) -> ChatMarkdownTable? {
        let segments = ChatMarkdownTableParser.segments(part)
        guard segments.count == 1, case .table(let table) = segments[0] else { return nil }
        return table
    }

    private func set(_ read: ChatMarkdownTable) -> NSAttributedString {
        let table = NSTextTable(), whole = NSMutableAttributedString()
        table.numberOfColumns = read.columnCount
        table.collapsesBorders = true
        let cell = CGSize(width: max(20, room.width / CGFloat(table.numberOfColumns) - 12), height: room.height / 2)
        for (row, said) in ([read.header] + read.rows).enumerated() {
            for column in 0..<table.numberOfColumns {
                let block = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
                block.setBorderColor(.lightGray)
                block.setWidth(0.5, type: .absoluteValueType, for: .border)
                block.setWidth(5, type: .absoluteValueType, for: .padding)
                let style = NSMutableParagraphStyle()
                style.textBlocks = [block]
                switch read.align(column) {
                case .leading: break
                case .center: style.alignment = .center
                case .trailing: style.alignment = .right
                }
                let words = inline(read.cell(said, column), bold: row == 0, in: cell)
                words.append(NSAttributedString(string: "\n", attributes: Self.plain()))
                words.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: words.length))
                whole.append(words)
            }
        }
        whole.append(Self.line(NSAttributedString(string: "", attributes: Self.plain()), after: 4))
        return whole
    }
}
