import Foundation

// Blueprint: | `TranscriptPress.swift` | Actor-owned transcript blocks, rendered paragraphs, none of which leave the process that draws them, and what is next for each reader after the version it shows (`next`), which it asks for once that one stands: its opening page alone first, a bigger step for a slow one, and after a step that could not be laid nothing until the page changes |

public struct TranscriptRenderedParagraph: Equatable, Sendable {
    public var block: TranscriptBlock
    public var body: AttributedString
    public var separator: AttributedString
    public var mapping: TranscriptRevealMapping
    var rendered: String?

    public init(block: TranscriptBlock, body: AttributedString, separator: AttributedString, mapping: TranscriptRevealMapping) {
        (self.block, self.body, self.separator, self.mapping) = (block, body, separator, mapping)
    }
}

public struct TranscriptRevealCut: Equatable, Sendable {
    public var utf8End: Int
    public var utf16End: Int
    public var markdownEnd: Int

    public init(utf8End: Int, utf16End: Int, markdownEnd: Int) {
        (self.utf8End, self.utf16End, self.markdownEnd) = (utf8End, utf16End, markdownEnd)
    }
}

public struct TranscriptLiveLine: Equatable, Sendable {
    public var rowID: String
    public var text: String
    public var glyphs: String
    public var streaming: Bool
    public var cuts: [String: [TranscriptRevealCut]]
    public var things: [String: TranscriptRevealCut] = [:]
}

public struct TranscriptReadMark: Equatable, Sendable {
    public let savedID: String?
    public let complete: Bool

    public init(savedID: String?, complete: Bool) {
        self.savedID = savedID
        self.complete = complete
    }
}

public struct TranscriptPressStep: Equatable, Sendable {
    public var version: Int
    public var edits: [TranscriptParagraphEdit]
    public var live: TranscriptLiveLine?
    public var issue: String?
    public var complete: Bool
    public var pageRows: Int?
    public var readMarks: [String: TranscriptReadMark] = [:]
    public var joints: [String: TranscriptJoint] = [:]
}

public struct TranscriptPressInput<Row: TranscriptRow>: Sendable {
    public var session: String
    public var presentation: String
    public var groups: [TranscriptGroup<Row>]
    public var cards: [String: [String]]
    public var faceEpoch: String
    public var face: @Sendable (Row) -> TranscriptRowFace
    public var door: TranscriptDoor
    public var liveID: String?
    public var liveText: String?
    public var openingParagraphs: Int
    public var openingAt: String?
    public var hasEarlierMessages: Bool
    public var pageRows: Int?
    public var readMarks: [String: TranscriptReadMark] = [:]

    public init(session: String, presentation: String, groups: [TranscriptGroup<Row>], cards: [String: [String]],
                faceEpoch: String, face: @escaping @Sendable (Row) -> TranscriptRowFace,
                door: TranscriptDoor, liveID: String?, liveText: String?,
                openingParagraphs: Int, openingAt: String? = nil, hasEarlierMessages: Bool = false, pageRows: Int? = nil) {
        (self.session, self.groups, self.cards) = (session, groups, cards)
        self.presentation = presentation
        (self.faceEpoch, self.face) = (faceEpoch, face)
        (self.door, self.liveID, self.liveText) = (door, liveID, liveText)
        (self.openingParagraphs, self.openingAt) = (openingParagraphs, openingAt)
        self.hasEarlierMessages = hasEarlierMessages
        self.pageRows = pageRows
    }
}

public actor TranscriptPress<Row: TranscriptRow> {
    public typealias RenderParagraph = @Sendable (TranscriptBlock, Double, Double, Date) throws -> TranscriptRenderedParagraph

    private struct Layout {
        var geometry: TranscriptReaderGeometry
        var render: RenderParagraph
    }

    private struct Printed: Equatable {
        var paragraphs: [TranscriptRenderedParagraph] = []
        var live: TranscriptLiveLine?
        var failure: String?
        var unconfirmedReply = false
        var complete = false
        var pageRows: Int?
        var readMarks: [String: TranscriptReadMark] = [:]
        var joints: [String: TranscriptJoint] = [:]
        var tail: (layout: UUID, range: Range<Int>, day: Date)?

        static func == (lhs: Self, rhs: Self) -> Bool {
            guard lhs.live == rhs.live, lhs.failure == rhs.failure,
                  lhs.unconfirmedReply == rhs.unconfirmedReply, lhs.complete == rhs.complete,
                  lhs.pageRows == rhs.pageRows, lhs.readMarks == rhs.readMarks, lhs.joints == rhs.joints else { return false }
            if let a = lhs.tail, let b = rhs.tail, a.layout == b.layout {
                return lhs.paragraphs[a.range].elementsEqual(rhs.paragraphs[b.range])
            }
            return lhs.paragraphs == rhs.paragraphs
        }

        var issue: String? {
            var causes: [String] = []
            if let failure { causes.append(failure) }
            if unconfirmedReply {
                causes.append("The reply finished but didn't load here. Reopen the conversation to see it.")
            }
            return causes.isEmpty ? nil : causes.joined(separator: "\n")
        }
    }

    private struct Format: Hashable {
        var width: Double
        var scale: Double
        var day = Calendar.current.startOfDay(for: Date())
        init(_ geometry: TranscriptReaderGeometry) { width = geometry.width.rounded(.down); scale = geometry.scale }

        var user: ParagraphFormat { .init(width: width, scale: scale, day: nil) }
        var gap: ParagraphFormat { .init(width: 0, scale: scale, day: day) }
        var body: ParagraphFormat { .init(width: 0, scale: scale, day: nil) }
        var keys: [ParagraphFormat] { [user, gap, body] }
    }

    private struct ParagraphFormat: Hashable {
        var width: Double
        var scale: Double
        var day: Date?
    }

    private struct Selection: Equatable {
        var groups: [TranscriptGroup<Row>]
        var cards: [String: [String]]
        var faceEpoch: String
        var door: TranscriptDoor
        var liveID: String?
        var liveText: String?
        var hasEarlierMessages: Bool
        var readMarks: [String: TranscriptReadMark]

        init(_ input: TranscriptPressInput<Row>) {
            groups = input.groups
            cards = input.cards; faceEpoch = input.faceEpoch; door = input.door
            liveID = input.liveID; liveText = input.liveText
            hasEarlierMessages = input.hasEarlierMessages
            readMarks = input.readMarks
        }
    }

    private struct Saved {
        var selection: Selection
        var value: Printed
        var complete: Bool
    }

    private final class Session {
        let cache = TranscriptBuildCache<Row>()
        var markdown = TranscriptLiveMarkdown()
        var paragraphs: [String: [ParagraphFormat: TranscriptRenderedParagraph]] = [:]
        var printed: [Format: [String: Saved]] = [:]
        private var recentFormats: [Format] = []

        func keep(_ value: Printed, input: TranscriptPressInput<Row>, format: Format, complete: Bool) {
            printed[format, default: [:]][input.presentation] =
                Saved(selection: Selection(input), value: value, complete: complete)
            recentFormats.removeAll { $0 == format }
            recentFormats.append(format)
            while recentFormats.count > 2 {
                let old = recentFormats.removeFirst()
                printed.removeValue(forKey: old)
                let expired = Set(old.keys).subtracting(recentFormats.flatMap(\.keys))
                for key in paragraphs.keys {
                    for format in expired { paragraphs[key]?.removeValue(forKey: format) }
                }
            }
        }

        func ready(_ input: TranscriptPressInput<Row>, format: Format) -> Saved? {
            guard let saved = printed[format]?[input.presentation], saved.selection == Selection(input) else { return nil }
            return saved
        }

        func revealed(_ value: Printed) {
            guard let live = value.live, !live.streaming else { return }
            for (format, values) in printed {
                for (presentation, previous) in values where previous.value.live?.rowID == live.rowID
                    && previous.value.live?.text == live.text && previous.value.live?.streaming == false {
                    var saved = previous
                    saved.value.live = nil
                    printed[format]?[presentation] = saved
                }
            }
        }
    }

    private final class Reader {
        var input: TranscriptPressInput<Row>
        let session: Session
        var current = Printed()
        var isPrinted = false
        var shown = Printed()
        var given: Printed?
        var version = 0
        var opening = true
        var unwrittenLiveRows: Set<String> = []
        init(_ input: TranscriptPressInput<Row>, session: Session) { self.input = input; self.session = session }
    }

    private var readers: [UUID: Reader] = [:]
    private var layouts: [UUID: Layout] = [:]
    private var sessions: [String: Session] = [:]
    private var pending: Set<UUID> = []
    private var asks: [UUID: CheckedContinuation<TranscriptPressStep?, Never>] = [:]
    private var printing = false
    private let log = ModuleLog(category: "TranscriptPress")

    public init() {}

    public func openReader(_ geometry: TranscriptReaderGeometry, render: @escaping RenderParagraph) {
        layouts[geometry.reader] = Layout(geometry: geometry, render: render)
    }

    public func next(reader id: UUID, after version: Int) async -> TranscriptPressStep? {
        guard layouts[id] != nil else { return nil }
        if let reader = readers[id] { stands(id, reader, at: version) }
        return await withCheckedContinuation { answer in
            asks.updateValue(answer, forKey: id)?.resume(returning: nil)
            hand(id)
        }
    }

    private func stands(_ id: UUID, _ reader: Reader, at version: Int) {
        guard let given = reader.given else { return }
        guard version == reader.version else { reader.opening = false; return }
        (reader.shown, reader.given) = (given, nil)
        guard reader.opening, !given.paragraphs.isEmpty else { return }
        reader.opening = false
        enqueue(id)
    }

    public func update(reader id: UUID, input: TranscriptPressInput<Row>) {
        guard let geometry = layouts[id]?.geometry else { return }
        let reader: Reader
        let mounting = readers[id] == nil
        if let existing = readers[id] {
            reader = existing
            reader.input = input
        } else {
            let session: Session
            if let existing = sessions[input.session] { session = existing }
            else { session = Session(); sessions[input.session] = session }
            reader = Reader(input, session: session)
            readers[id] = reader
        }
        if let liveID = input.liveID, input.liveText?.isEmpty == false { reader.unwrittenLiveRows.insert(liveID) }
        for group in input.groups.reversed() {
            for row in group.messages { reader.unwrittenLiveRows.remove(row.id) }
            if reader.unwrittenLiveRows.isEmpty { break }
        }
        if mounting, let saved = reader.session.ready(input, format: Format(geometry)) {
            reader.current = Self.openingPage(saved.value, input: input)
            log("reuse session=%@ reader=%@ paragraphs=%ld renders=0", input.session, id.uuidString, saved.value.paragraphs.count)
            publish(id, reader)
            if !reader.current.paragraphs.isEmpty { return }
        }
        enqueue(id)
    }

    public func live(reader id: UUID, rowID: String, text: String) -> Bool {
        guard let reader = readers[id], reader.input.liveID == rowID,
              let group = reader.input.groups.last, !group.isToolGroup, let row = group.messages.first,
              row.role == "assistant", row.id == rowID, let shown = reader.input.liveText, !shown.isEmpty, text.utf8.starts(with: shown.utf8) else { return false }
        if shown.utf8.count == text.utf8.count { return true }
        reader.input.liveText = text
        schedule(id)
        return true
    }

    private func printTail(_ reader: Reader, row: Row, text: String, layout: Layout, format: Format,
                           tail: (layout: UUID, range: Range<Int>, day: Date)) -> Bool {
        let input = reader.input
        let readable = ChatRichContentParser.visibleText(TranscriptGrouping.readableText(text))
        let pieces = reader.session.markdown.pieces(rowID: row.id, text: readable)
        var blocks = TranscriptBuilder.rowBlocks(row, face: input.face(row), slots: [],
            live: .init(rowID: row.id, waiting: input.door.live?.waiting ?? ""), prepared: pieces)
        guard !blocks.isEmpty else { return false }
        let previous = tail.range.lowerBound > 0 ? reader.current.paragraphs[tail.range.lowerBound - 1].block : nil
        blocks[0].lead = TranscriptBuilder.lead(for: blocks[0], after: previous)
        do {
            let paragraphs = try blocks.map { block in
                try render(block, layout: layout, format: format, session: reader.session, revealID: row.id).paragraph
            }
            reader.current.paragraphs.replaceSubrange(tail.range, with: paragraphs)
            let start = tail.range.lowerBound
            reader.current.tail = (tail.layout, start..<(start + paragraphs.count), format.day)
            reader.current.live = TranscriptLiveMarkdown.line(paragraphs, rowID: row.id, text: readable, streaming: true)
        } catch {
            reader.current.tail = nil
            reader.current.failure = "Transcript rendering failed: " + error.localizedDescription
        }
        publish(layout.geometry.reader, reader)
        return true
    }

    public func resize(_ geometry: TranscriptReaderGeometry, render: RenderParagraph? = nil) {
        let id = geometry.reader
        guard var layout = layouts[id], layout.geometry != geometry else { return }
        layout.geometry = geometry
        if let render { layout.render = render }
        layouts[id] = layout
        if readers[id] != nil { enqueue(id) }
    }

    public func revealed(reader id: UUID, rowID: String) {
        guard let reader = readers[id], reader.current.live?.rowID == rowID,
              reader.current.live?.streaming == false else { return }
        reader.session.revealed(reader.current)
        reader.current.live = nil
        publish(id, reader)
    }

    public func remove(reader id: UUID) {
        layouts.removeValue(forKey: id)
        readers.removeValue(forKey: id)
        pending.remove(id)
        asks.removeValue(forKey: id)?.resume(returning: nil)
    }

    public func forgetSessions(except kept: Set<String>) {
        let read = Set(readers.values.map(\.input.session))
        sessions = sessions.filter { kept.contains($0.key) || read.contains($0.key) }
    }

    private func enqueue(_ id: UUID) {
        readers[id]?.current.tail = nil
        schedule(id)
    }

    private func schedule(_ id: UUID) {
        pending.insert(id)
        guard !printing else { return }
        printing = true
        Task { await drain() }
    }

    private func drain() async {
        while let next = pending.first {
            pending.remove(next)
            if let reader = readers[next] { await printReader(next, reader) }
        }
        printing = false
    }

    private func printReader(_ id: UUID, _ reader: Reader) async {
        guard let layout = layouts[id] else { return }
        guard !reader.opening || reader.current.paragraphs.isEmpty else { return }
        let input = reader.input
        let format = Format(layout.geometry)
        let session = reader.session
        if !reader.opening, let tail = reader.current.tail, tail.day == format.day,
           let row = input.groups.last?.messages.first, row.id == input.liveID,
           let text = input.liveText, printTail(reader, row: row, text: text, layout: layout, format: format, tail: tail) { return }
        if !reader.opening, let saved = session.ready(input, format: format), saved.complete {
            reader.current = saved.value
            reader.current.pageRows = input.pageRows
            publish(id, reader)
            return
        }
        var prepared: [String: [TranscriptPiece]] = [:]
        var liveText: String?
        if let liveID = input.liveID, let row = input.groups.lazy.flatMap(\.messages).first(where: { $0.id == liveID }) {
            let text = input.liveText ?? row.content
            let readable = ChatRichContentParser.visibleText(TranscriptGrouping.readableText(text))
            prepared[liveID] = session.markdown.pieces(rowID: liveID, text: readable)
            liveText = readable
        }
        let cards = input.cards
        func build(_ groups: [TranscriptGroup<Row>]) -> TranscriptDocument {
            var door = input.door
            door.live = input.liveID.map { .init(rowID: $0, waiting: input.door.live?.waiting ?? "") }
            return TranscriptBuilder.build(TranscriptThread(
                groups: groups, face: input.face,
                cards: { cards[$0] ?? [] }, faceEpoch: input.faceEpoch,
                livePieces: prepared, door: door
            ), cache: session.cache)
        }
        if reader.opening {
            let at = input.openingAt.flatMap { row in input.groups.firstIndex { $0.messages.contains { $0.id == row } } }
            let room = input.groups.count - (at ?? 0)
            var count = min(max(1, input.openingParagraphs / 4), room)
            while true {
                let groups = at.map { Array(input.groups[$0...].prefix(count)) } ?? Array(input.groups.suffix(count))
                let document = build(groups)
                let page = Self.openingRange(document.blocks, from: at == nil ? nil : 0, joints: document.joints, lines: input.openingParagraphs)
                if page != nil || count == room {
                    await printDocument(document, reader: reader, layout: layout, input: input, format: format, liveText: liveText,
                                        page: page, complete: count == input.groups.count)
                    return
                }
                count += min(count, room - count)
            }
        }
        await printDocument(build(input.groups), reader: reader, layout: layout,
                            input: input, format: format, liveText: liveText, complete: true)
    }

    private func printDocument(_ document: TranscriptDocument, reader: Reader, layout: Layout,
                               input: TranscriptPressInput<Row>, format: Format, liveText: String?,
                               page: Range<Int>? = nil, complete: Bool) async {
        let geometry = layout.geometry
        let id = geometry.reader
        let session = reader.session
        let opening = reader.current.paragraphs.isEmpty
        let revealID = liveText == nil ? reader.current.live?.rowID : input.liveID
        var renders = 0
        do {
            let priority: [Int]
            let restyling = !opening && reader.current.paragraphs.lazy.map(\.block).elementsEqual(document.blocks)
            if opening || (restyling && geometry.viewport.isEmpty && reader.version == 0) {
                let page = page ?? Self.openingRange(document.blocks, from: nil, joints: document.joints, lines: input.openingParagraphs)
                priority = Array(page ?? document.blocks.indices)
            } else if restyling, !geometry.viewport.isEmpty {
                priority = document.blocks.indices.filter { geometry.viewport.contains(document.blocks[$0].id) }
            } else { priority = [] }
            if !priority.isEmpty {
                var visible = opening ? Printed() : reader.current
                for target in priority {
                    let result = try render(document.blocks[target], layout: layout, format: format, session: session, revealID: revealID)
                    if result.rendered { renders += 1 }
                    if opening { visible.paragraphs.append(result.paragraph) }
                    else { visible.paragraphs[target] = result.paragraph }
                }
                visible.readMarks = input.readMarks
                visible.live = liveLine(reader, paragraphs: visible.paragraphs, input: input, text: liveText)
                if opening { visible.joints = Self.openingJoints(visible.paragraphs, of: document.joints, input: input) }
                reader.current = visible
                if opening { session.keep(visible, input: input, format: format, complete: false) }
                if renders > 0 { log("viewport session=%@ reader=%@ count=%ld", input.session, id.uuidString, renders) }
                publish(id, reader)
                if opening { return }
                await Task.yield()
                guard readers[id] === reader, layouts[id]?.geometry == geometry, !pending.contains(id) else { return }
            }
            let ready = Set(priority)
            var paragraphs: [TranscriptRenderedParagraph] = []
            paragraphs.reserveCapacity(document.blocks.count)
            for (position, block) in document.blocks.enumerated() {
                if ready.contains(position) { paragraphs.append(reader.current.paragraphs[position]); continue }
                let result = try render(block, layout: layout, format: format, session: session, revealID: revealID)
                if result.rendered { renders += 1 }
                paragraphs.append(result.paragraph)
            }
            let live = liveLine(reader, paragraphs: paragraphs, input: input, text: liveText)
            reader.current = Printed(paragraphs: paragraphs, live: live, complete: complete && !input.hasEarlierMessages && input.door.apart.isEmpty,
                                     pageRows: complete ? input.pageRows : nil, readMarks: input.readMarks, joints: document.joints)
            if !pending.contains(id), let liveID = input.liveID,
               let start = paragraphs.firstIndex(where: { $0.block.messageID == liveID }) {
                let end = paragraphs[start...].firstIndex(where: { $0.block.messageID != liveID }) ?? paragraphs.endIndex
                reader.current.tail = (UUID(), start..<end, format.day)
            }
            session.keep(reader.current, input: input, format: format, complete: complete)
            if renders > 0 {
                log("render session=%@ reader=%@ count=%ld paragraphs=%ld", input.session, id.uuidString, renders, paragraphs.count)
            }
        } catch {
            reader.current.failure = "Transcript rendering failed: " + error.localizedDescription
        }
        publish(id, reader)
    }

    private func render(_ block: TranscriptBlock, layout: Layout, format: Format, session: Session, revealID: String?) throws
        -> (paragraph: TranscriptRenderedParagraph, rendered: Bool) {
        let paragraphFormat: ParagraphFormat = switch block.kind {
        case .user: format.user
        case .gap: format.gap
        default: format.body
        }
        let reveal = block.messageID == revealID && block.id.hasPrefix(block.messageID + "#")
        var paragraph: TranscriptRenderedParagraph
        let rendered: Bool
        if let cached = session.paragraphs[block.id]?[paragraphFormat], cached.block == block {
            guard reveal, cached.mapping == .mapped([]) else { return (cached, false) }
            paragraph = cached
            rendered = false
        } else {
            paragraph = try layout.render(block, format.width, format.scale, format.day)
            rendered = true
        }
        if reveal {
            let rendered = String(paragraph.body.characters)
            paragraph.rendered = rendered
            paragraph.mapping = TranscriptRevealMapping(block, rendered: rendered)
        }
        session.paragraphs[block.id, default: [:]][paragraphFormat] = paragraph
        return (paragraph, rendered)
    }

    private static func openingRange(_ blocks: [TranscriptBlock], from first: Int?, joints: [String: TranscriptJoint], lines: Int) -> Range<Int>? {
        var covered = 0
        func covers(_ block: TranscriptBlock) -> Bool {
            guard block.foldGroup == nil else { return false }
            if case .attachment = block.kind { covered += 15 } else { covered += 1 + block.source.count / 80 }
            return covered >= lines * 2
        }
        guard let first else { return blocks.lastIndex(where: covers).map { $0..<blocks.count } }
        for place in blocks[first...].indices {
            if place > first, joints[blocks[place].id] != nil { return first..<place }
            if covers(blocks[place]) { return first..<(place + 1) }
        }
        return nil
    }

    private static func openingJoints(_ page: [TranscriptRenderedParagraph], of joints: [String: TranscriptJoint],
                                      input: TranscriptPressInput<Row>) -> [String: TranscriptJoint] {
        guard let first = page.first?.block.id else { return [:] }
        let shown = Set(page.map(\.block.messageID))
        var joints = joints.filter { joint in page.contains { $0.block.id == joint.key } }, place = 0
        for group in input.groups {
            if let joint = group.messages.first.flatMap({ input.door.apart[$0.id] }) { place = joint.start + joint.rows }
            for row in group.messages {
                if shown.contains(row.id) {
                    joints[first] = place > 0 ? TranscriptJoint(above: nil, below: row.id, start: 0, rows: place, day: nil) : nil
                    return joints
                }
                place += 1
            }
        }
        return joints
    }

    private static func openingPage(_ printed: Printed, input: TranscriptPressInput<Row>) -> Printed {
        let blocks = printed.paragraphs.map(\.block), at = input.openingAt.flatMap { row in blocks.firstIndex { $0.messageID == row } }
        var page = printed
        page.paragraphs = Array(printed.paragraphs[openingRange(blocks, from: at, joints: printed.joints, lines: input.openingParagraphs)
            ?? (at ?? 0)..<blocks.count])
        page.joints = openingJoints(page.paragraphs, of: printed.joints, input: input)
        page.tail = nil
        page.pageRows = nil
        page.complete = printed.complete && page.paragraphs.count == printed.paragraphs.count
        if let live = printed.live {
            page.live = TranscriptLiveMarkdown.line(page.paragraphs.filter { $0.block.messageID == live.rowID },
                                                   rowID: live.rowID, text: live.text, streaming: live.streaming)
        }
        return page
    }

    private func liveLine(_ reader: Reader, paragraphs: [TranscriptRenderedParagraph], input: TranscriptPressInput<Row>,
                          text: String?) -> TranscriptLiveLine? {
        if let rowID = input.liveID, let text {
            return TranscriptLiveMarkdown.line(paragraphs.filter { $0.block.messageID == rowID }, rowID: rowID, text: text, streaming: true)
        }
        if let rowID = reader.current.live?.rowID,
           let row = input.groups.lazy.flatMap(\.messages).first(where: { $0.id == rowID }) {
            let text = ChatRichContentParser.visibleText(TranscriptGrouping.readableText(input.face(row).words ?? row.content))
            return TranscriptLiveMarkdown.line(paragraphs.filter { $0.block.messageID == rowID }, rowID: rowID, text: text, streaming: false)
        }
        return nil
    }

    private func publish(_ id: UUID, _ reader: Reader) {
        reader.current.unconfirmedReply = reader.input.liveID == nil && !reader.unwrittenLiveRows.isEmpty
        reader.isPrinted = true
        hand(id)
    }

    private func hand(_ id: UUID) {
        guard let reader = readers[id], reader.isPrinted,
              reader.version == 0 || reader.current != (reader.given ?? reader.shown), let ask = asks.removeValue(forKey: id) else { return }
        let edits: [TranscriptParagraphEdit]
        if let a = reader.shown.tail, let b = reader.current.tail, a.layout == b.layout {
            edits = TranscriptParagraphEdit.between(reader.shown.paragraphs[a.range], reader.current.paragraphs[b.range])
        } else { edits = TranscriptParagraphEdit.between(reader.shown.paragraphs[...], reader.current.paragraphs[...]) }
        reader.version += 1
        reader.given = reader.current
        ask.resume(returning: TranscriptPressStep(version: reader.version, edits: edits, live: reader.current.live,
            issue: reader.current.issue, complete: reader.current.complete, pageRows: reader.current.pageRows,
            readMarks: reader.current.readMarks, joints: reader.current.joints))
    }
}
