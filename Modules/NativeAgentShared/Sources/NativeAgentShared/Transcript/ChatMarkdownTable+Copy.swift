import Foundation
// Blueprint: | `ChatMarkdownTable+Copy.swift` | A table's rows as tab-separated text and as HTML, for another app to paste |

extension ChatMarkdownTable {
    public static func tabSeparated(_ rows: [[String]]) -> String {
        var text = "", width = 1
        for row in rows {
            for column in 0..<max(width, row.count) {
                if column > 0 { text += "\t" }
                let cell = row.indices.contains(column) ? row[column] : ""
                text += SheetTable.encoded(cell, delimiter: "\t", alone: column == 0 && width == 1)
            }
            width = max(width, row.count)
            text += "\n"
        }
        return text
    }

    public static func html(_ rows: [[String]], aligns: [Align], rightToLeft: Bool) -> String {
        func cell(_ tag: String, _ value: String, _ column: Int) -> String {
            let side = aligns.indices.contains(column) ? aligns[column] : .leading
            let edge = (side == .trailing) == rightToLeft ? "left" : "right"
            let align = side == .center ? "center" : edge
            return "<\(tag) dir=\"auto\" style=\"text-align:\(align)\">\(escaped(value))</\(tag)>"
        }
        let lines = rows.enumerated().map { index, row in
            "<tr>" + row.enumerated().map { cell(index == 0 ? "th" : "td", $1, $0) }.joined() + "</tr>"
        }
        guard let head = lines.first else { return "" }
        let direction = rightToLeft ? "rtl" : "ltr"
        return "<meta charset=\"utf-8\"><table dir=\"\(direction)\"><thead>\(head)</thead><tbody>\(lines.dropFirst().joined())</tbody></table>"
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
