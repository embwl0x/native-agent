import Foundation

// Blueprint: | `ChatMarkdownTable.swift` | `ChatMarkdownTableParser`: pure prose segmentation and alignment/cell parsing of transcript tables |

public struct ChatMarkdownTable: Equatable, Sendable {
    public enum Align: Equatable, Sendable { case leading, center, trailing }

    public var header: [String]
    public var aligns: [Align]
    public var rows: [[String]]
    public var unfinished: Bool?

    public init(header: [String], aligns: [Align], rows: [[String]]) {
        self.header = header
        self.aligns = aligns
        self.rows = rows
    }

    public var columnCount: Int { max(header.count, rows.lazy.map(\.count).max() ?? 0) }

    func styled(_ row: [String], _ column: Int) -> AttributedString {
        let value = cell(row, column)
        return value.isEmpty || TranscriptDocument.isPlain(value) ? AttributedString(value) : ChatRichContentParser.inline(value).presentation
    }

    public func align(_ column: Int) -> Align {
        aligns.indices.contains(column) ? aligns[column] : .leading
    }

    public func cell(_ row: [String], _ column: Int) -> String {
        row.indices.contains(column) ? row[column] : ""
    }
}

public enum ChatProseSegment: Equatable, Sendable {
    case text(String)
    case table(ChatMarkdownTable)
}

public enum ChatMarkdownTableParser {
    private static let cache = ChatContentCache<[ChatProseSegment]>()

    public static func rest() { cache.rest() }

    static func canJoinTable(_ line: String) -> Bool { line.contains("|") }

    static func header(_ line: String, separator: String) -> (cells: [String], aligns: [ChatMarkdownTable.Align])? {
        guard canJoinTable(line), let aligns = separatorAligns(separator) else { return nil }
        let header = cells(line)
        guard !header.isEmpty, header.count == aligns.count else { return nil }
        return (header, aligns)
    }

    static func isBodyRow(_ line: String) -> Bool {
        canJoinTable(line) && separatorAligns(line) == nil
    }

    public static func segments(_ text: String) -> [ChatProseSegment] {
        guard canJoinTable(text) else { return [.text(text)] }
        if let hit = cache.lookup(text) { return hit }

        let lines = text.components(separatedBy: "\n")
        var out: [ChatProseSegment] = []
        var pending: [String] = []
        var index = 0

        func flushText() {
            guard !pending.isEmpty else { return }
            let joined = pending.joined(separator: "\n")
            pending.removeAll()
            guard !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            out.append(.text(joined))
        }

        while index < lines.count {
            let line = lines[index]
            if index + 1 < lines.count, let header = Self.header(line, separator: lines[index + 1]) {
                var body: [[String]] = []
                var cursor = index + 2
                while cursor < lines.count, isBodyRow(lines[cursor]) {
                    body.append(cells(lines[cursor]))
                    cursor += 1
                }
                flushText()
                out.append(.table(ChatMarkdownTable(header: header.cells, aligns: header.aligns, rows: body)))
                index = cursor
                continue
            }
            pending.append(line)
            index += 1
        }
        flushText()

        let result = out.isEmpty ? [.text(text)] : out
        cache.insertIfAbsent(result, for: text)
        return result
    }

    private static func cells(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|"), !trimmed.hasSuffix("\\|") { trimmed.removeLast() }
        var out: [String] = []
        var current = ""
        var escaped = false
        for ch in trimmed {
            if escaped {
                if ch != "|" { current.append("\\") }
                current.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "|" {
                out.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(ch)
            }
        }
        if escaped { current.append("\\") }
        out.append(current.trimmingCharacters(in: .whitespaces))
        return out
    }

    private static func separatorAligns(_ line: String) -> [ChatMarkdownTable.Align]? {
        guard line.contains("-"), canJoinTable(line) else { return nil }
        let parts = cells(line)
        guard !parts.isEmpty else { return nil }
        var aligns: [ChatMarkdownTable.Align] = []
        for part in parts {
            var body = part
            let left = body.hasPrefix(":")
            let right = body.hasSuffix(":")
            if left { body.removeFirst() }
            if right, !body.isEmpty { body.removeLast() }
            guard !body.isEmpty, body.allSatisfy({ $0 == "-" }) else { return nil }
            aligns.append(left && right ? .center : (right ? .trailing : .leading))
        }
        return aligns
    }
}
