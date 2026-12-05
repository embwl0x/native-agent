import CoreGraphics
import Foundation
// Blueprint: | `StreamingParagraphText.swift` | Visible streaming paragraph words and incomplete markup edges |

public enum StreamingParagraphText {
    nonisolated public static let paragraphGap: CGFloat = 10

    nonisolated public static func closingEdge(_ text: Substring) -> String {
        var edge = String(text)
        var bold: [Range<String.Index>] = []
        var index = edge.startIndex
        while index < edge.endIndex {
            let character = edge[index]
            if character == "\\" {
                index = edge.index(after: index)
                if index < edge.endIndex { index = edge.index(after: index) }
            } else if character == "`" {
                let ticks = edge[index...].prefix { $0 == "`" }
                if let close = edge[ticks.endIndex...].range(of: String(ticks)) {
                    index = close.upperBound
                    continue
                }
                if ticks.endIndex == edge.endIndex {
                    edge.removeSubrange(index...)
                } else {
                    edge += ticks
                }
                return edge
            } else if character == "*", edge[edge.index(after: index)...].first == "*" {
                let next = edge.index(index, offsetBy: 2)
                bold.append(index..<next)
                index = next
            } else {
                index = edge.index(after: index)
            }
        }
        if bold.count % 2 == 1, let open = bold.last {
            var tail = edge[open.upperBound...]
            if tail.hasSuffix("*"), !tail.hasSuffix("\\*") { tail = tail.dropLast() }
            // A closing `**` after a space does not close.
            let words = tail[..<(tail.lastIndex { !$0.isWhitespace }.map(tail.index(after:)) ?? tail.startIndex)]
            edge = words.isEmpty ? String(edge[..<open.lowerBound]) : String(edge[..<words.endIndex]) + "**"
        } else if edge.hasSuffix("*"), edge.dropLast().last?.isWhitespace ?? true {
            edge.removeLast()
        }
        return edge
    }

    /// Splits at each blank line, dropping the break. A break still at the stream's edge adds nothing until the next paragraph's first word.
    nonisolated public static func paragraphs(_ text: Substring) -> [Substring] {
        var out: [Substring] = []
        var start = text.startIndex
        while let range = text[start...].range(of: "\n\n") {
            if range.lowerBound > start { out.append(text[start..<range.lowerBound]) }
            start = range.upperBound
            while start < text.endIndex, text[start] == "\n" { start = text.index(after: start) }
        }
        if start < text.endIndex || out.isEmpty { out.append(text[start...]) }
        return out
    }
}
