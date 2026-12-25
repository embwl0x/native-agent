import Foundation

// Blueprint: | `TranscriptMarkdown.swift` | A message's markdown as document pieces (paragraphs, lists, headings, quotes, code, tables), stamped as blocks |

extension TranscriptBlock.Kind {
    public var quotedText: String? {
        guard case .quote(let runs) = self else { return nil }
        let text = runs.map(\.text).joined().replacingOccurrences(of: "\u{2028}", with: "\n")
        return text.contains(where: { !$0.isWhitespace }) ? text : nil
    }
}

extension TranscriptDocument {
    public static func stamp(_ pieces: [TranscriptPiece], messageID: String, role: String, lead: TranscriptBlock.Lead) -> [TranscriptBlock] {
        var out: [TranscriptBlock] = []
        out.reserveCapacity(pieces.count)
        for (index, piece) in pieces.enumerated() {
            let blockLead: TranscriptBlock.Lead = index == 0 ? lead
                : (piece.isListItem && pieces[index - 1].isListItem ? .listItem : .paragraph)
            out.append(TranscriptBlock(id: TranscriptBlockID.words(messageID, index), messageID: messageID, role: role, kind: piece.kind,
                                       source: piece.source, lead: blockLead, foldGroup: nil))
        }
        return out
    }


    public static func linePieces(_ text: String, ink: TranscriptBlock.Ink) -> [TranscriptPiece] {
        var out: [TranscriptPiece] = []
        var plain: [Substring] = []
        var quote: [Substring] = []
        func flushPlain() {
            let body = plain.joined(separator: "\n")
            plain.removeAll()
            guard body.contains(where: { !$0.isWhitespace }) else { return }
            out.append(TranscriptPiece(kind: .reply(runs: inline(body), ink: ink), source: body))
        }
        func flushQuote() {
            guard !quote.isEmpty else { return }
            let body = quote.map { line -> Substring in
                let marked = line.drop { $0 == " " || $0 == "\t" }.dropFirst()
                return marked.first == " " ? marked.dropFirst() : marked
            }.joined(separator: "\n")
            out.append(TranscriptPiece(kind: .quote(runs: inline(body)), source: quote.joined(separator: "\n")))
            quote.removeAll()
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.drop { $0 == " " || $0 == "\t" }
            if let heading = headingText(trimmed) {
                flushPlain()
                flushQuote()
                out.append(TranscriptPiece(kind: .heading(runs: inline(heading)), source: String(line)))
            } else if trimmed.first == ">" {
                flushPlain()
                quote.append(line)
            } else {
                flushQuote()
                plain.append(line)
            }
        }
        flushPlain()
        flushQuote()
        return out
    }

    public static func headingText(_ trimmed: Substring) -> String? {
        let hashes = trimmed.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes) else { return nil }
        let rest = trimmed.dropFirst(hashes)
        guard rest.first == " " else { return nil }
        return rest.trimmingCharacters(in: .whitespaces)
    }

    public static func flattened(_ pieces: [TranscriptPiece]) -> [TranscriptRun] {
        var out: [TranscriptRun] = []
        for (index, piece) in pieces.enumerated() {
            let body: [TranscriptRun]
            switch piece.kind {
            case .reply(let runs, _): body = runs
            case .heading(let runs): body = runs.map { run in var bold = run; bold.bold = true; return bold }
            case .quote(let runs): body = [TranscriptRun(text: "> ")] + runs
            case .listItem(let marker, let depth, let runs):
                var prefix = TranscriptRun(text: String(repeating: " ", count: depth) + marker + " ")
                prefix.listPrefix = true
                body = [prefix] + runs
            case .code(_, let text): body = [TranscriptRun(text: text, code: true)]
            default: body = [TranscriptRun(text: lineBreaks(piece.source))]
            }
            if index > 0 {
                let separator = piece.isListItem && pieces[index - 1].isListItem ? "\n" : "\n\n"
                append(TranscriptRun(text: separator), to: &out)
            }
            for run in body { append(run, to: &out) }
        }
        return out
    }

    public static func inline(_ text: String) -> [TranscriptRun] {
        guard !text.isEmpty else { return [] }
        if isPlain(text) { return [TranscriptRun(text: text)] }
        let outcome = ChatRichContentParser.inline(text)
        guard case .parsed(let styled) = outcome else { return [TranscriptRun(text: lineBreaks(String(outcome.presentation.characters)))] }
        var out: [TranscriptRun] = []
        for run in styled.runs {
            let intent = run.inlinePresentationIntent ?? []
            append(TranscriptRun(text: lineBreaks(String(styled[run.range].characters)), bold: intent.contains(.stronglyEmphasized),
                                 italic: intent.contains(.emphasized), code: intent.contains(.code),
                                 strike: intent.contains(.strikethrough), link: run.link), to: &out)
        }
        return out
    }

    private static let markdownBytes: [Bool] = {
        var table = [Bool](repeating: false, count: 256)
        for byte in Array("*_`[]<>\\&~:@!\n\r\t".utf8) + [0] { table[Int(byte)] = true }
        return table
    }()

    public static func isPlain(_ text: String) -> Bool {
        guard let first = text.first, let last = text.last, !first.isWhitespace, !last.isWhitespace else { return false }
        return !text.utf8.contains { markdownBytes[Int($0)] } && !text.contains("www.")
    }

    public static func append(_ run: TranscriptRun, to runs: inout [TranscriptRun]) {
        guard !run.text.isEmpty else { return }
        if let last = runs.last, !last.listPrefix, !run.listPrefix, last.bold == run.bold, last.italic == run.italic, last.code == run.code, last.strike == run.strike,
           last.link == run.link {
            runs[runs.count - 1].text += run.text
        } else {
            runs.append(run)
        }
    }

    public static func lineBreaks(_ text: String) -> String {
        guard text.utf8.contains(13) || text.utf8.contains(0xC2) else { return text }
        return text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{85}", with: "\n")
    }

    public static func tableSource(_ table: ChatMarkdownTable) -> String {
        let rule = table.header.indices.map { column -> String in
            switch table.align(column) {
            case .leading: "---"
            case .center: ":---:"
            case .trailing: "---:"
            }
        }
        return ([table.header, rule] + table.rows).map { cells in
            "| " + cells.map { $0.replacingOccurrences(of: "|", with: "\\|") }.joined(separator: " | ") + " |"
        }.joined(separator: "\n")
    }
}

extension TranscriptDocument {
    public static func replyPieces(_ text: String, ink: TranscriptBlock.Ink, edge: Bool) -> [TranscriptPiece] {
        let content = ChatRichContentParser.blocks(text)
        var out: [TranscriptPiece] = []
        for (blockIndex, block) in content.enumerated() {
            switch block {
            case .code(let language, let code):
                out.append(TranscriptPiece(kind: .code(language: language ?? "", text: TranscriptRevealMapping.oneParagraph(code)),
                                           source: "```" + (language ?? "") + "\n" + code + "\n```"))
            case .prose(let prose):
                let segments = ChatMarkdownTableParser.segments(prose)
                for (segmentIndex, segment) in segments.enumerated() {
                    switch segment {
                    case .table(var table):
                        if edge, blockIndex == content.count - 1, segmentIndex == segments.count - 1, text.last?.isNewline == false {
                            table.unfinished = true
                        }
                        out.append(TranscriptPiece(kind: .attachment(.table(table)), source: tableSource(table)))
                    case .text(let segmentText):
                        let atEdge = edge && blockIndex == content.count - 1 && segmentIndex == segments.count - 1
                        out += prosePieces(segmentText, ink: ink, edge: atEdge)
                    }
                }
            }
        }
        return out
    }

    public static func prosePieces(_ text: String, ink: TranscriptBlock.Ink, edge: Bool) -> [TranscriptPiece] {
        let paragraphs = StreamingParagraphText.paragraphs(Substring(text))
        var out: [TranscriptPiece] = []
        for (index, raw) in paragraphs.enumerated() {
            var paragraph = raw.trimmingCharacters(in: .newlines)
            if edge, index == paragraphs.count - 1 { paragraph = StreamingParagraphText.closingEdge(Substring(paragraph)) }
            guard paragraph.contains(where: { !$0.isWhitespace }) else { continue }
            let rows = ChatRichContentParser.listRows(paragraph)
            guard rows.contains(where: { $0.marker != nil }) else {
                out += linePieces(paragraph, ink: ink)
                continue
            }
            for row in rows where row.marker != nil || !row.text.isEmpty {
                guard let marker = row.marker else {
                    out += linePieces(row.text, ink: ink)
                    continue
                }
                let source = String(repeating: " ", count: row.indent) + (marker == "•" ? "-" : marker) + " " + row.text
                out.append(TranscriptPiece(kind: .listItem(marker: marker, depth: row.indent, runs: inline(row.text)), source: source))
            }
        }
        return out
    }
}

public struct TranscriptPiece: Equatable, Sendable {
    public var kind: TranscriptBlock.Kind
    public var source: String

    public init(kind: TranscriptBlock.Kind, source: String) {
        self.kind = kind
        self.source = source
    }

    public var isListItem: Bool {
        if case .listItem = kind { return true }
        return false
    }
}
