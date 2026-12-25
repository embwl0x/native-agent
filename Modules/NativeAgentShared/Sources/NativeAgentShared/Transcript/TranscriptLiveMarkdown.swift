import Foundation

// Blueprint: | `TranscriptLiveMarkdown.swift` | Incremental complete markdown blocks, one reparsed open tail and source-to-glyph reveal cuts, with where each placed thing stands among them |

struct TranscriptLiveMarkdown {
    private var rowID = ""
    private var source = ""
    private var scanned = 0
    private var committed = 0
    private var fence: Int?
    private var possibleHeader: (line: String, start: Int, heading: Bool, listItem: Bool)?
    private var tableOpen = false
    private var complete: [TranscriptPiece] = []

    mutating func pieces(rowID: String, text: String) -> [TranscriptPiece] {
        if self.rowID != rowID || !text.utf8.starts(with: source.utf8) {
            self = Self()
            self.rowID = rowID
        }
        source = text
        let utf8 = text.utf8
        var cursor = utf8.index(utf8.startIndex, offsetBy: scanned)
        while let newline = utf8[cursor...].firstIndex(of: 10) {
            let end = utf8.index(after: newline)
            let raw = String(text[cursor..<newline])
            let line = raw.trimmingCharacters(in: .whitespaces)
            let start = scanned
            scanned = utf8.distance(from: utf8.startIndex, to: end)
            cursor = end
            let ticks = line.prefix { $0 == "`" }.count
            let opensFence = fence == nil && ticks >= 3 && !line.dropFirst(ticks).contains("`")
            if let opened = fence {
                if ticks >= opened, line.dropFirst(ticks).trimmingCharacters(in: .whitespaces).isEmpty {
                    fence = nil
                    commit(through: scanned)
                }
                continue
            }
            if tableOpen {
                if !opensFence, ChatMarkdownTableParser.isBodyRow(raw) { continue }
                tableOpen = false
                commit(through: start)
            }
            if let header = possibleHeader {
                possibleHeader = nil
                if !opensFence, ChatMarkdownTableParser.header(header.line, separator: raw) != nil {
                    tableOpen = true
                    continue
                }
                if header.heading || header.listItem { commit(through: header.start) }
                if header.heading { commit(through: start) }
            }
            if opensFence {
                commit(through: start)
                fence = ticks
                continue
            }
            let heading = TranscriptDocument.headingText(Substring(line)) != nil
            let listItem = ChatRichContentParser.listRows(line).first?.marker != nil
            if ChatMarkdownTableParser.canJoinTable(raw) {
                possibleHeader = (raw, start, heading, listItem)
                continue
            }
            if heading || listItem { commit(through: start) }
            if line.isEmpty || heading { commit(through: scanned) }
        }
        let start = utf8.index(utf8.startIndex, offsetBy: committed)
        return complete + TranscriptDocument.replyPieces(String(text[start...]), ink: .primary, edge: true)
    }

    private mutating func commit(through end: Int) {
        guard end > committed else { return }
        let utf8 = source.utf8
        let from = utf8.index(utf8.startIndex, offsetBy: committed)
        let to = utf8.index(utf8.startIndex, offsetBy: end)
        complete += TranscriptDocument.replyPieces(String(source[from..<to]), ink: .primary, edge: false)
        committed = end
    }

    static func line(_ paragraphs: [TranscriptRenderedParagraph], rowID: String, text: String, streaming: Bool) -> TranscriptLiveLine {
        var result: [String: [TranscriptRevealCut]] = [:]
        var things: [String: TranscriptRevealCut] = [:]
        var glyphs = ""
        for paragraph in paragraphs {
            guard paragraph.block.id.hasPrefix(paragraph.block.messageID + "#") else {
                if case .attachment = paragraph.block.kind {
                    things[paragraph.block.id] = TranscriptRevealCut(utf8End: glyphs.utf8.count,
                        utf16End: paragraph.body.characters.reduce(0) { $0 + $1.utf16.count }, markdownEnd: paragraph.block.source.utf8.count)
                }
                continue
            }
            guard case .mapped(let cuts) = paragraph.mapping, let rendered = paragraph.rendered else { continue }
            if !glyphs.isEmpty { glyphs += "\n\n" }
            let offset = glyphs.utf8.count
            result[paragraph.block.id] = cuts.map { cut in
                TranscriptRevealCut(utf8End: offset + cut.utf8End, utf16End: cut.utf16End, markdownEnd: cut.markdownEnd)
            }
            glyphs += rendered
        }
        return TranscriptLiveLine(rowID: rowID, text: text, glyphs: glyphs, streaming: streaming, cuts: result, things: things)
    }
}
