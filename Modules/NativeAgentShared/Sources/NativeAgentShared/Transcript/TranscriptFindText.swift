import Foundation
// Blueprint: | `TranscriptFindText.swift` | `TranscriptFindText`: the words of one transcript block that can be found, decided once for the body that searches and the window that marks from what its place draws: running text and code as one piece, and a table's cells, a card's or shown view's title, line and rows (each under its row's item), a step's file names and the names of the settings it changed as pieces of their own, every match in each with its offset; a view taken out has only its title, what could not be opened has the line that says so, and what is only counted, waited for, pictured or quoted from elsewhere over a message has none |

public enum TranscriptFindPart: String, Codable, Sendable {
    case text, cell, code, step, card, view, attachment

    public var spoken: String {
        switch self {
        case .text: "in a message"
        case .cell: "in a table"
        case .code: "in code"
        case .step: "in a step"
        case .card: "in a card"
        case .view: "in a view"
        case .attachment: "in a file's name"
        }
    }
}

public struct TranscriptFindText: Equatable, Sendable {
    public enum Kind: Hashable, Sendable {
        case words, title, line, value, failure, heading, caption, cell(Int), thing(String)
    }

    public struct Source: Hashable, Sendable {
        public let item: FaceItemID?
        public let kind: Kind

        public init(_ kind: Kind, of item: FaceItemID? = nil) { (self.kind, self.item) = (kind, item) }
    }

    public struct Piece: Equatable, Sendable {
        public let source: Source
        public let text: String
        public let start: Int
    }

    public struct Place: Equatable, Sendable {
        public let piece: Int
        public let range: NSRange
    }

    public let part: TranscriptFindPart
    public let pieces: [Piece]

    private init(_ part: TranscriptFindPart, _ text: String, start: Int = 0) {
        self.part = part
        pieces = [Piece(source: Source(.words), text: text, start: start)]
    }

    private typealias Drawn = (source: Source, text: String)

    private static func drawn(_ kind: Kind, _ text: String?, of item: FaceItemID? = nil) -> Drawn { (source: Source(kind, of: item), text: text ?? "") }

    private init?(_ part: TranscriptFindPart, _ drawn: [Drawn]) {
        self.part = part
        var start = 0
        pieces = drawn.compactMap { source, text in
            guard !text.isEmpty else { return nil }
            defer { start += text.utf16.count }
            return Piece(source: source, text: text, start: start)
        }
        guard !pieces.isEmpty else { return nil }
    }

    public init?(cells: [String]) {
        self.init(.cell, cells.enumerated().map { Self.drawn(.cell($0.offset), $0.element) })
    }

    public init?(things: [FaceResolvedAttachment]) {
        self.init(.attachment, things.filter { $0.kind != TranscriptAttachmentKind.image.rawValue && !$0.isGone }
            .map { Self.drawn(.thing($0.id), $0.title) })
    }

    public init?(_ block: TranscriptBlock) {
        func said(_ runs: [TranscriptRun]) -> String { TranscriptDocument.lineBreaks(runs.map(\.text).joined()) }
        switch block.kind {
        case .user(let runs, _, _), .reply(let runs, _), .heading(let runs), .quote(let runs): self.init(.text, said(runs))
        case .listItem(let marker, _, let runs): self.init(.text, said(runs), start: marker.utf16.count + 2)
        case .code(_, let source): self.init(.code, TranscriptRevealMapping.oneParagraph(source))
        case .foldDetail(let line, _):
            self.init(.step, TranscriptRevealMapping.oneParagraph(line))
        case .change(let change): self.init(.step, TranscriptRevealMapping.oneParagraph(change.line))
        case .foldHeadline, .gap, .hand: return nil
        case .attachment(let ref): self.init(ref, resolved: nil)
        }
    }

    public init?(_ ref: TranscriptAttachmentRef, resolved: FaceResolvedAttachment?, away: Bool = false) {
        if case .table(let table) = ref {
            let columns = table.columnCount
            var cells = table.plain(table.header, columns: columns)
            for row in table.rows { cells += table.plain(row, columns: columns) }
            self.init(cells: cells)
            return
        }
        if case .settings(let changes) = ref {
            self.init(.step, changes.map { change in
                Self.drawn(.title, change.title, of: FaceItemID(section: FaceView.drawnID(TranscriptChange.settingMark, scope: "face"),
                                                               row: change.setting ?? change.about))
            })
            return
        }
        guard let resolved else { return nil }
        var drawn: [Drawn] = away ? [] : [Self.drawn(.failure, resolved.failure?.message)]
        let part: TranscriptFindPart
        switch ref {
        case .voice:
            part = .text
            if resolved.resource != nil { drawn.append(Self.drawn(.words, resolved.text)) }
        case .envelope:
            part = .text
            drawn.append(Self.drawn(.words, resolved.text))
        case .file:
            part = .attachment
            drawn.append(Self.drawn(.title, resolved.title))
        case .card, .approval, .trouble:
            part = .card
            if let card = resolved.card { drawn += Self.rows(card) } else { drawn.append(Self.drawn(.words, resolved.text)) }
        case .view:
            part = .view
            if let drawing = resolved.view { drawn += Self.view(drawing, away: away) }
        case .table, .image, .images, .shown, .open, .settings: return nil
        }
        self.init(part, drawn)
    }

    public init?(card: PartFace) { self.init(.card, Self.rows(card)) }

    public init?(view: ViewDrawing) { self.init(.view, Self.view(view, away: false)) }

    private static func view(_ drawing: ViewDrawing, away: Bool) -> [Drawn] {
        let heading = drawn(.heading, drawing.view.title)
        return away ? [heading] : [heading, drawn(.caption, drawing.face.line)] + rows(drawing.face)
    }

    private static func rows(_ face: PartFace) -> [Drawn] {
        face.showing.sections.flatMap { section -> [Drawn] in
            section.drawn(on: FaceView.door).rows.flatMap(\.lineRows).flatMap { row -> [Drawn] in
                let item = FaceItemID(section: FaceView.drawnID(section, scope: "face"), row: row.id)
                return [drawn(.title, row.title, of: item), drawn(.line, row.detail, of: item), drawn(.value, row.value, of: item)]
            }
        }
    }

    public var length: Int { pieces.last.map { $0.start + $0.text.utf16.count } ?? 0 }

    public func count(of words: FindWords) -> Int {
        var count = 0
        for piece in pieces { words.each(in: piece.text) { _ in count += 1 } }
        return count
    }

    public func places(of words: FindWords) -> [Place] {
        var places: [Place] = []
        for (index, piece) in pieces.enumerated() {
            words.each(in: piece.text) { places.append(Place(piece: index, range: $0)) }
        }
        return places
    }

    public func range(_ place: Place) -> NSRange {
        NSRange(location: pieces[place.piece].start + place.range.location, length: place.range.length)
    }
}
