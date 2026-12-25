import Foundation
import NativeAgentShared
// Blueprint: | `SheetFile.swift` | Rows written as an Excel workbook: one sheet with its heading row bold and held in place, amounts, grouped numbers and percentages as numbers in their own form, everything else as the words it is |

enum SheetFile {
    private enum Style: Int { case plain, heading, grouped, groupedCents, money, moneyCents, percent, percentParts }

    struct Row {
        let width: Int
        let cells: [(column: Int, value: String)]

        init(width: Int, cells: [(column: Int, value: String)]) { self.width = width; self.cells = cells }

        init(_ values: [String]) {
            self.init(width: values.count, cells: values.enumerated().filter { !$0.element.isEmpty }.map { (column: $0.offset, value: $0.element) })
        }
    }

    static func xlsx(_ rows: [Row], name: String) throws -> Data {
        let width = rows.map(\.width).max() ?? 0
        guard rows.count <= 1_048_576, width <= 16_384, !rows.contains(where: { $0.cells.contains { $0.value.utf16.count > 32_767 } }) else {
            throw MakeStudio.Refusal(reason: "too_large_for_excel", message: """
                Excel holds 1,048,576 rows, 16,384 columns and 32,767 characters in a cell, and this has more. Nothing was written.
                """)
        }
        var archive = StoredZip()
        for (path, words) in [
            ("[Content_Types].xml", """
                <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">\
                <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>\
                <Default Extension="xml" ContentType="application/xml"/>\
                <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>\
                <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>\
                <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/></Types>
                """),
            ("_rels/.rels", relations([("officeDocument", "xl/workbook.xml")])),
            ("xl/workbook.xml", """
                <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" \
                xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">\
                <sheets><sheet name="\(escaped(sheetName(name)))" sheetId="1" r:id="rId1"/></sheets></workbook>
                """),
            ("xl/_rels/workbook.xml.rels", relations([("worksheet", "worksheets/sheet1.xml"), ("styles", "styles.xml")])),
            ("xl/styles.xml", styles),
            ("xl/worksheets/sheet1.xml", sheet(rows, width: width)),
        ] { archive.add(path, Data(("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n" + words).utf8)) }
        return archive.closed()
    }

    private static func relations(_ targets: [(kind: String, target: String)]) -> String {
        "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">" + targets.enumerated().map { index, row in
            "<Relationship Id=\"rId\(index + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/\(row.kind)\" Target=\"\(row.target)\"/>"
        }.joined() + "</Relationships>"
    }

    private static let styles = """
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">\
        <numFmts count="2"><numFmt numFmtId="164" formatCode="&quot;$&quot;#,##0"/><numFmt numFmtId="165" formatCode="&quot;$&quot;#,##0.00"/></numFmts>\
        <fonts count="2"><font><sz val="12"/><name val="Calibri"/></font><font><b/><sz val="12"/><name val="Calibri"/></font></fonts>\
        <fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills>\
        <borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>\
        <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>\
        <cellXfs count="8"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>\
        <xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/>
        """ + [3, 4, 164, 165, 9, 10].map {
            "<xf numFmtId=\"\($0)\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\" applyNumberFormat=\"1\"/>"
        }.joined() + "</cellXfs></styleSheet>"

    private static func sheet(_ rows: [Row], width: Int) -> String {
        var words = "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\">"
        if rows.count > 1 {
            words += "<sheetViews><sheetView workbookViewId=\"0\"><pane ySplit=\"1\" topLeftCell=\"A2\" activePane=\"bottomLeft\" state=\"frozen\"/></sheetView></sheetViews>"
        }
        if width > 0 {
            var longest = Array(repeating: 8, count: width)
            for row in rows.prefix(2_000) { for (column, value) in row.cells { longest[column] = max(longest[column], min(value.count, 60)) } }
            words += "<cols>" + longest.enumerated().map { "<col min=\"\($0 + 1)\" max=\"\($0 + 1)\" width=\"\($1 + 3)\" customWidth=\"1\"/>" }.joined() + "</cols>"
        }
        words += "<sheetData>"
        let letters = (0..<width).map(SheetTable.letters)
        for (index, row) in rows.enumerated() {
            words += "<row r=\"\(index + 1)\">"
            for (column, value) in row.cells {
                let place = letters[column] + String(index + 1)
                if index > 0, let number = Self.number(value) {
                    words += "<c r=\"\(place)\" s=\"\(number.style.rawValue)\"><v>\(number.value)</v></c>"
                } else {
                    let style = index == 0 && rows.count > 1 ? Style.heading : .plain
                    words += "<c r=\"\(place)\" s=\"\(style.rawValue)\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(escaped(value))</t></is></c>"
                }
            }
            words += "</row>"
        }
        return words + "</sheetData></worksheet>"
    }

    private static func number(_ said: String) -> (value: String, style: Style)? {
        var rest = Substring(said.trimmingCharacters(in: .whitespaces))
        guard rest.count <= 24 else { return nil }
        let negative = rest.hasPrefix("-")
        if negative { rest = rest.dropFirst() }
        let money = rest.hasPrefix("$"), percent = rest.hasSuffix("%")
        guard !money || !percent else { return nil }
        if money { rest = rest.dropFirst() }
        if percent { rest = rest.dropLast() }
        let halves = rest.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(halves.count) else { return nil }
        let groups = halves[0].split(separator: ",", omittingEmptySubsequences: false), parts = halves.count == 2 ? halves[1] : ""
        guard groups.count == 1 || (1...3).contains(groups[0].count) && groups.dropFirst().allSatisfy({ $0.count == 3 }) else { return nil }
        let whole = groups.joined()
        guard !whole.isEmpty, halves.count == 1 || !parts.isEmpty, whole.count + parts.count <= 15, whole == "0" || !whole.hasPrefix("0"),
              (whole + parts).utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        let plain = (negative ? "-" : "") + whole + (parts.isEmpty ? "" : "." + parts)
        if percent {
            guard let value = Decimal(string: plain, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
            return ("\(value / 100)", parts.isEmpty ? .percent : .percentParts)
        }
        if money { return (plain, parts.isEmpty ? .money : .moneyCents) }
        return (plain, groups.count == 1 ? .plain : parts.isEmpty ? .grouped : .groupedCents)
    }

    private static func sheetName(_ name: String) -> String {
        let kept = String(name.map { "[]:*?/\\'".contains($0) ? " " : $0 }).trimmingCharacters(in: .whitespacesAndNewlines)
        var short = ""
        for character in kept where short.utf16.count + String(character).utf16.count <= 31 { short.append(character) }
        return short.isEmpty ? "Sheet 1" : short
    }

    private static func escaped(_ words: String) -> String {
        var safe = String.UnicodeScalarView()
        let given = Array(words.unicodeScalars)
        func coded(_ scalar: Unicode.Scalar) -> String.UnicodeScalarView {
            let digits = String(scalar.value, radix: 16, uppercase: true)
            return ("_x" + String(repeating: "0", count: 4 - digits.count) + digits + "_").unicodeScalars
        }
        for (index, scalar) in given.enumerated() {
            switch scalar {
            case "_" where index + 6 < given.count && given[index + 1] == "x" && given[index + 6] == "_"
                && given[(index + 2)...(index + 5)].allSatisfy(\.properties.isASCIIHexDigit): safe.append(contentsOf: coded(scalar))
            case "&": safe.append(contentsOf: "&amp;".unicodeScalars)
            case "<": safe.append(contentsOf: "&lt;".unicodeScalars)
            case ">": safe.append(contentsOf: "&gt;".unicodeScalars)
            case "\"": safe.append(contentsOf: "&quot;".unicodeScalars)
            case "\t", "\n": safe.append(scalar)
            case _ where scalar.value < 0x20 || scalar.value == 0xFFFE || scalar.value == 0xFFFF: safe.append(contentsOf: coded(scalar))
            default: safe.append(scalar)
            }
        }
        return String(safe)
    }
}
