import AppKit
import Foundation
// Blueprint: | `WordFile.swift` | A document's words written as a Word file: headings as headings, lists, tables, links, emphasis and code as they were set, its pictures inside it, on the region's paper with its page's number at the foot |

struct WordFile {
    let paper: CGSize
    let margin: CGFloat

    private struct Made {
        var body = ""
        var relations: [String] = []
        var media: [(name: String, data: Data)] = []
        var pictures = 0

        mutating func relates(_ kind: String, _ target: String, outside: Bool = false) -> String {
            let id = "rId\(relations.count + 1)"
            relations.append("<Relationship Id=\"\(id)\" Type=\"\(WordFile.office)/relationships/\(kind)\" Target=\"\(WordFile.escaped(target))\"\(outside ? " TargetMode=\"External\"" : "")/>")
            return id
        }
    }

    private static let office = "http://schemas.openxmlformats.org/officeDocument/2006"
    private static let package = "http://schemas.openxmlformats.org/package/2006"
    private static let word = "xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\" xmlns:r=\"\(office)/relationships\""
    private static let drawing = "http://schemas.openxmlformats.org/drawingml/2006"
    private static let kinds = "application/vnd.openxmlformats-officedocument.wordprocessingml"

    func written(_ words: NSAttributedString, title: String) -> Data {
        var made = Made()
        for (kind, target) in [("styles", "styles.xml"), ("fontTable", "fontTable.xml"), ("footer", "footer1.xml")] { _ = made.relates(kind, target) }
        lay(words, into: &made)
        let edge = Self.twips(margin)
        made.body += """
            <w:sectPr><w:footerReference w:type="default" r:id="rId3"/><w:pgSz w:w="\(Self.twips(paper.width))" w:h="\(Self.twips(paper.height))"/>\
            <w:pgMar w:top="\(edge)" w:right="\(edge)" w:bottom="\(edge)" w:left="\(edge)" w:header="\(edge / 2)" w:footer="\(edge / 2)" w:gutter="0"/></w:sectPr>
            """
        var archive = StoredZip()
        let parts: [(String, String)] = [
            ("[Content_Types].xml", """
                <Types xmlns="\(Self.package)/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>\
                <Default Extension="xml" ContentType="application/xml"/><Default Extension="png" ContentType="image/png"/><Default Extension="jpeg" ContentType="image/jpeg"/>\
                <Override PartName="/word/document.xml" ContentType="\(Self.kinds).document.main+xml"/>\
                <Override PartName="/word/styles.xml" ContentType="\(Self.kinds).styles+xml"/>\
                <Override PartName="/word/fontTable.xml" ContentType="\(Self.kinds).fontTable+xml"/>\
                <Override PartName="/word/footer1.xml" ContentType="\(Self.kinds).footer+xml"/>\
                <Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/></Types>
                """),
            ("_rels/.rels", """
                <Relationships xmlns="\(Self.package)/relationships"><Relationship Id="rId1" Type="\(Self.office)/relationships/officeDocument" Target="word/document.xml"/>\
                <Relationship Id="rId2" Type="\(Self.package)/relationships/metadata/core-properties" Target="docProps/core.xml"/></Relationships>
                """),
            ("docProps/core.xml", """
                <cp:coreProperties xmlns:cp="\(Self.package)/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/">\
                <dc:title>\(Self.escaped(title))</dc:title></cp:coreProperties>
                """),
            ("word/document.xml", """
                <w:document \(Self.word) xmlns:wp="\(Self.drawing)/wordprocessingDrawing" xmlns:a="\(Self.drawing)/main" xmlns:pic="\(Self.drawing)/picture">\
                <w:body>\(made.body)</w:body></w:document>
                """),
            ("word/_rels/document.xml.rels", "<Relationships xmlns=\"\(Self.package)/relationships\">" + made.relations.joined() + "</Relationships>"),
            ("word/styles.xml", Self.styles),
            ("word/fontTable.xml", """
                <w:fonts \(Self.word)><w:font w:name="\(DocumentWords.face)"><w:altName w:val="Georgia"/><w:family w:val="roman"/></w:font>\
                <w:font w:name="\(DocumentWords.codeFace)"><w:altName w:val="Consolas"/><w:family w:val="modern"/><w:pitch w:val="fixed"/></w:font></w:fonts>
                """),
            ("word/footer1.xml", """
                <w:ftr \(Self.word)><w:p><w:pPr><w:jc w:val="center"/></w:pPr><w:fldSimple w:instr=" PAGE "><w:r><w:rPr><w:color w:val="808080"/>\
                <w:sz w:val="\(Int(DocumentFile.small * 2))"/></w:rPr><w:t>1</w:t></w:r></w:fldSimple></w:p></w:ftr>
                """),
        ]
        for (path, part) in parts { archive.add(path, Data(("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n" + part).utf8)) }
        for (name, data) in made.media { archive.add("word/media/" + name, data) }
        return archive.closed()
    }

    private static let styles: String = {
        let sizes: [CGFloat] = [22, 17, 14, 12.5, DocumentWords.body, DocumentWords.body]
        let headings: [String] = sizes.enumerated().map { index, size in
            """
            <w:style w:type="paragraph" w:styleId="Heading\(index + 1)"><w:name w:val="heading \(index + 1)"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/>\
            <w:pPr><w:keepNext/><w:outlineLvl w:val="\(index)"/></w:pPr><w:rPr><w:b/><w:sz w:val="\(Int(size * 2))"/></w:rPr></w:style>
            """
        }
        return """
            <w:styles \(word)><w:docDefaults><w:rPrDefault><w:rPr>\(fonts(DocumentWords.face))<w:sz w:val="\(Int(DocumentWords.body * 2))"/></w:rPr></w:rPrDefault>\
            <w:pPrDefault/></w:docDefaults><w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/></w:style>\
            \(headings.joined())</w:styles>
            """
    }()

    private func lay(_ words: NSAttributedString, into made: inout Made) {
        let text = words.string as NSString
        var at = 0, table: (whole: NSTextTable, rows: [[String]])?
        func close(_ made: inout Made) {
            guard let done = table else { return }
            table = nil
            let columns = max(1, done.whole.numberOfColumns), width = Self.twips(paper.width - margin * 2) / columns
            let lines = ["top", "left", "bottom", "right", "insideH", "insideV"].map { "<w:\($0) w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"AAAAAA\"/>" }.joined()
            let sides = ["top", "left", "bottom", "right"].map { "<w:\($0) w:w=\"100\" w:type=\"dxa\"/>" }.joined()
            let grid = String(repeating: "<w:gridCol w:w=\"\(width)\"/>", count: columns)
            made.body += "<w:tbl><w:tblPr><w:tblW w:w=\"5000\" w:type=\"pct\"/><w:tblBorders>\(lines)</w:tblBorders><w:tblCellMar>\(sides)</w:tblCellMar></w:tblPr><w:tblGrid>\(grid)</w:tblGrid>"
            for (row, cells) in done.rows.enumerated() {
                let filled = cells.map { "<w:tc><w:tcPr><w:tcW w:w=\"\(width)\" w:type=\"dxa\"/></w:tcPr>\($0)</w:tc>" }.joined()
                made.body += "<w:tr>\(row == 0 ? "<w:trPr><w:tblHeader/></w:trPr>" : "")\(filled)</w:tr>"
            }
            made.body += "</w:tbl>"
        }
        while at < text.length {
            let range = text.paragraphRange(for: NSRange(location: at, length: 0))
            at = NSMaxRange(range)
            var said = range
            while said.length > 0, text.character(at: NSMaxRange(said) - 1) == 10 { said.length -= 1 }
            let face = unsafe words.attributes(at: range.location, effectiveRange: nil), style = face[.paragraphStyle] as? NSParagraphStyle
            let written = "<w:p>" + Self.paragraph(style, heading: face[DocumentWords.heading] as? Int) + runs(words, said, into: &made) + "</w:p>"
            if let cell = style?.textBlocks.first as? NSTextTableBlock {
                if table?.whole !== cell.table {
                    close(&made)
                    table = (cell.table, [])
                }
                if cell.startingColumn == 0 { table?.rows.append([]) }
                if let last = table?.rows.indices.last { table?.rows[last].append(written) }
            } else {
                close(&made)
                made.body += written
            }
        }
        close(&made)
    }

    private static func paragraph(_ style: NSParagraphStyle?, heading: Int?) -> String {
        guard let style else { return "" }
        let hang = style.headIndent - style.firstLineHeadIndent
        var marks = "<w:pPr>"
        if let heading { marks += "<w:pStyle w:val=\"Heading\(heading)\"/>" }
        if hang > 0, let tab = style.tabStops.first { marks += "<w:tabs><w:tab w:val=\"left\" w:pos=\"\(twips(tab.location))\"/></w:tabs>" }
        marks += "<w:spacing w:before=\"\(twips(style.paragraphSpacingBefore))\" w:after=\"\(twips(style.paragraphSpacing))\" w:line=\"264\" w:lineRule=\"auto\"/>"
        if style.headIndent > 0 {
            let hanging = hang > 0 ? " w:hanging=\"\(twips(hang))\"" : ""
            marks += "<w:ind w:left=\"\(twips(style.headIndent))\"\(hanging)/>"
        }
        if style.alignment == .right || style.alignment == .center { marks += "<w:jc w:val=\"\(style.alignment == .right ? "right" : "center")\"/>" }
        return marks + "</w:pPr>"
    }

    private func runs(_ words: NSAttributedString, _ range: NSRange, into made: inout Made) -> String {
        var written = "", at = range.location
        while at < NSMaxRange(range) {
            var reach = NSRange()
            let face = unsafe words.attributes(at: at, longestEffectiveRange: &reach, in: range)
            at = NSMaxRange(reach)
            if let placed = face[DocumentWords.picture] as? DocumentPicture.Placed {
                written += picture(placed, into: &made)
                continue
            }
            let run = "<w:r>" + Self.face(face) + Self.said((words.string as NSString).substring(with: reach)) + "</w:r>"
            if let link = face[.link] as? URL {
                written += "<w:hyperlink r:id=\"\(made.relates("hyperlink", link.absoluteString, outside: true))\">\(run)</w:hyperlink>"
            } else { written += run }
        }
        return written
    }

    private static func face(_ face: [NSAttributedString.Key: Any]) -> String {
        let font = face[.font] as? NSFont, traits = font?.fontDescriptor.symbolicTraits ?? []
        var marks = traits.contains(.monoSpace) ? fonts(DocumentWords.codeFace) : ""
        if traits.contains(.bold) { marks += "<w:b/>" }
        if traits.contains(.italic) { marks += "<w:i/>" }
        if face[.strikethroughStyle] != nil { marks += "<w:strike/>" }
        if let ink = (face[.foregroundColor] as? NSColor)?.usingColorSpace(.sRGB) {
            let parts = [ink.redComponent, ink.greenComponent, ink.blueComponent].map { Int(($0 * 255).rounded()) }
            if parts != [0, 0, 0] {
                marks += "<w:color w:val=\"" + parts.map { ($0 < 16 ? "0" : "") + String($0, radix: 16, uppercase: true) }.joined() + "\"/>"
            }
        }
        if let size = font?.pointSize { marks += "<w:sz w:val=\"\(Int((size * 2).rounded()))\"/>" }
        if face[.link] != nil { marks += "<w:u w:val=\"single\"/>" }
        return "<w:rPr>" + marks + "</w:rPr>"
    }

    private static func said(_ words: String) -> String {
        var written = "", held = ""
        func close() {
            if !held.isEmpty { written += "<w:t xml:space=\"preserve\">\(escaped(held))</w:t>" }
            held = ""
        }
        for character in words {
            switch character {
            case "\t": close(); written += "<w:tab/>"
            case "\u{2028}", "\n", "\r\n", "\r": close(); written += "<w:br/>"
            default: held.append(character)
            }
        }
        close()
        return written
    }

    private func picture(_ placed: DocumentPicture.Placed, into made: inout Made) -> String {
        made.pictures += 1
        let number = made.pictures, name = "picture\(number).\(placed.picture.type)"
        made.media.append((name, placed.picture.data))
        let id = made.relates("image", "media/" + name)
        let size = "cx=\"\(Int(placed.size.width * 12_700))\" cy=\"\(Int(placed.size.height * 12_700))\"", said = Self.escaped(placed.said)
        return """
            <w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0"><wp:extent \(size)/><wp:docPr id="\(number)" name="Picture \(number)" descr="\(said)"/>\
            <a:graphic><a:graphicData uri="\(Self.drawing)/picture"><pic:pic><pic:nvPicPr><pic:cNvPr id="\(number)" name="\(name)" descr="\(said)"/><pic:cNvPicPr/></pic:nvPicPr>\
            <pic:blipFill><a:blip r:embed="\(id)"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>\
            <pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext \(size)/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic>\
            </wp:inline></w:drawing></w:r>
            """
    }

    private static func fonts(_ name: String) -> String { "<w:rFonts w:ascii=\"\(name)\" w:hAnsi=\"\(name)\" w:cs=\"\(name)\"/>" }

    private static func twips(_ points: CGFloat) -> Int { Int((points * 20).rounded()) }

    private static func escaped(_ words: String) -> String {
        var safe = ""
        for scalar in words.unicodeScalars {
            switch scalar {
            case "&": safe += "&amp;"
            case "<": safe += "&lt;"
            case ">": safe += "&gt;"
            case "\"": safe += "&quot;"
            case _ where scalar.value < 0x20 && scalar != "\t" && scalar != "\n" || scalar.value == 0xFFFE || scalar.value == 0xFFFF: break
            default: safe.unicodeScalars.append(scalar)
            }
        }
        return safe
    }
}
