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
    public var streaming: Bool
    final class Part: Equatable, Sendable {
        let id: String
        let base: Int
        let glyphs: String?
        let cuts: [TranscriptRevealCut]
        var end: Int { base + (glyphs?.utf8.count ?? 0) }

        init(id: String, base: Int, glyphs: String?, cuts: [TranscriptRevealCut]) {
            (self.id, self.base, self.glyphs, self.cuts) = (id, base, glyphs, cuts)
        }

        static func == (a: Part, b: Part) -> Bool {
            a === b || (a.id == b.id && a.base == b.base && a.glyphs == b.glyphs && a.cuts == b.cuts)
        }

        func firstCut(after byte: Int) -> Int {
            var low = 0, high = cuts.count
            while low < high {
                let mid = low + (high - low) / 2
                if base + cuts[mid].utf8End <= byte { low = mid + 1 } else { high = mid }
            }
            return low
        }
    }
    var parts: [Part] = []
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
    public var openingLine: (marker: String, answer: String)?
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
        var format: Format?
        var positions: [String: Int] = [:]
        var tailPositions: [String: Int] = [:]
        var live: TranscriptLiveLine?
        var failure: String?
        var unconfirmedReply = false
        var complete = false
        var pageRows: Int?
        var readMarks: [String: TranscriptReadMark] = [:]
        var joints: [String: TranscriptJoint] = [:]
        var tail: (layout: UUID, range: Range<Int>, day: Date)?

        mutating func index(_ format: Format) {
            self.format = format
            let end = tail?.range.lowerBound ?? paragraphs.count
            positions = [:]
            positions.reserveCapacity(end)
            for i in 0..<end { positions[paragraphs[i].block.id] = i }
            indexTail(from: end)
        }

        mutating func indexTail(from start: Int) {
            tailPositions = [:]
            for i in start..<paragraphs.count { tailPositions[paragraphs[i].block.id] = i }
        }

        func cached(_ block: TranscriptBlock, for key: ParagraphFormat) -> TranscriptRenderedParagraph? {
            guard format?.key(block) == key, let i = positions[block.id] ?? tailPositions[block.id],
                  paragraphs[i].block == block else { return nil }
            return paragraphs[i]
        }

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
        func key(_ block: TranscriptBlock) -> ParagraphFormat {
            switch block.kind {
            case .user: user
            case .gap: gap
            default: body
            }
        }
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
        var opening: String?
    }

    private final class Session {
        let cache = TranscriptBuildCache<Row>()
        var markdown = TranscriptLiveMarkdown()
        var printed: [Format: [String: Saved]] = [:]
        private var recentFormats: [Format] = []

        func keep(_ value: Printed, input: TranscriptPressInput<Row>, format: Format, complete: Bool) {
            printed[format, default: [:]][input.presentation] =
                Saved(selection: Selection(input), value: value, complete: complete, opening: input.openingLine?.marker ?? input.openingAt)
            used(format)
        }

        private func used(_ format: Format) {
            guard recentFormats.last != format else { return }
            recentFormats.removeAll { $0 == format }
            recentFormats.append(format)
            if recentFormats.count > 2 { printed.removeValue(forKey: recentFormats.removeFirst()) }
        }

        func ready(_ input: TranscriptPressInput<Row>, format: Format) -> Saved? {
            guard let saved = printed[format]?[input.presentation], saved.selection == Selection(input) else { return nil }
            used(format)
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
        if mounting, let saved = reader.session.ready(input, format: Format(geometry)),
           let page = Self.openingPage(saved, input: input) {
            reader.current = page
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
            let start = tail.range.lowerBound
            var kept = 0
            while kept < min(tail.range.count, blocks.count), kept < (reader.current.live?.parts.count ?? 0),
                  reader.current.paragraphs[start + kept].block == blocks[kept] {
                kept += 1
            }
            let pages = [reader.current]
            let paragraphs = try blocks.dropFirst(kept).map { block in
                try render(block, layout: layout, format: format, pages: pages, revealID: row.id).paragraph
            }
            let from = start + kept
            for old in reader.current.paragraphs[from..<tail.range.upperBound] { reader.current.tailPositions[old.block.id] = nil }
            reader.current.paragraphs.replaceSubrange(from..<tail.range.upperBound, with: paragraphs)
            for i in from..<(from + paragraphs.count) { reader.current.tailPositions[reader.current.paragraphs[i].block.id] = i }
            reader.current.tail = (tail.layout, start..<(start + blocks.count), format.day)
            var line = reader.current.live ?? TranscriptLiveLine(rowID: row.id, text: readable, streaming: true)
            line.text = readable
            line.parts.removeSubrange(kept...)
            line.append(paragraphs)
            reader.current.live = line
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

    private func pages(in session: Session) -> [Printed] {
        var pages = readers.values.compactMap { $0.session === session ? $0.current : nil }
        for saved in session.printed.values { pages.append(contentsOf: saved.values.map(\.value)) }
        return pages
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
                let page = Self.openingRange(document.blocks, input: input, joints: document.joints,
                                             exhausted: count == room, targeted: at != nil)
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
        let pages = self.pages(in: session)
        var renders = 0
        do {
            let priority: [Int]
            let restyling = !opening && reader.current.paragraphs.lazy.map(\.block).elementsEqual(document.blocks)
            if opening || (restyling && geometry.viewport.isEmpty && reader.version == 0) {
                let page = page ?? Self.openingRange(document.blocks, input: input, joints: document.joints, exhausted: true)
                priority = Array(page ?? document.blocks.indices)
            } else if restyling, !geometry.viewport.isEmpty {
                priority = document.blocks.indices.filter { geometry.viewport.contains(document.blocks[$0].id) }
            } else { priority = [] }
            if !priority.isEmpty {
                var visible = opening ? Printed() : reader.current
                for target in priority {
                    let result = try render(document.blocks[target], layout: layout, format: format, pages: pages, revealID: revealID)
                    if result.rendered { renders += 1 }
                    if opening { visible.paragraphs.append(result.paragraph) }
                    else { visible.paragraphs[target] = result.paragraph }
                }
                visible.readMarks = input.readMarks
                visible.live = liveLine(reader, paragraphs: visible.paragraphs, input: input, text: liveText)
                if opening { visible.joints = Self.openingJoints(visible.paragraphs, of: document.joints, input: input) }
                if opening {
                    visible.index(format)
                    session.keep(visible, input: input, format: format, complete: false)
                } else { visible.format = nil }
                reader.current = visible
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
                let result = try render(block, layout: layout, format: format, pages: pages, revealID: revealID)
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
            reader.current.index(format)
            session.keep(reader.current, input: input, format: format, complete: complete)
            if renders > 0 {
                log("render session=%@ reader=%@ count=%ld paragraphs=%ld", input.session, id.uuidString, renders, paragraphs.count)
            }
        } catch {
            reader.current.failure = "Transcript rendering failed: " + error.localizedDescription
        }
        publish(id, reader)
    }

    private func render(_ block: TranscriptBlock, layout: Layout, format: Format, pages: [Printed], revealID: String?) throws
        -> (paragraph: TranscriptRenderedParagraph, rendered: Bool) {
        let paragraphFormat = format.key(block)
        let reveal = block.messageID == revealID && block.id.hasPrefix(block.messageID + "#")
        var paragraph: TranscriptRenderedParagraph
        let rendered: Bool
        if let cached = pages.lazy.compactMap({ $0.cached(block, for: paragraphFormat) }).first {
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
        return (paragraph, rendered)
    }

    private static func openingRange<Blocks: RandomAccessCollection>(_ blocks: Blocks, input: TranscriptPressInput<Row>,
        joints: [String: TranscriptJoint], exhausted: Bool, targeted: Bool = true) -> Range<Int>?
        where Blocks.Element == TranscriptBlock, Blocks.Index == Int {
        var covered = 0
        func covers(_ block: TranscriptBlock) -> Bool {
            guard block.foldGroup == nil else { return false }
            if case .attachment = block.kind { covered += 15 } else { covered += 1 + block.source.count / 80 }
            return covered >= input.openingParagraphs * 2
        }
        var first: Int?
        var through = blocks.startIndex
        if targeted, let line = input.openingLine {
            let answer = blocks.firstIndex { $0.messageID == line.answer && $0.isAnswer }
            let marker = line.marker == line.answer ? answer : blocks.firstIndex { $0.id == line.marker }
            guard exhausted || marker != nil && answer != nil else { return nil }
            first = marker ?? answer
            through = answer ?? through
        } else if targeted, let row = input.openingAt {
            first = blocks.firstIndex { $0.messageID == row }
            if first == nil && !exhausted { return nil }
        }
        guard let first else {
            if let start = blocks.lastIndex(where: covers) { return start..<blocks.endIndex }
            return exhausted ? blocks.startIndex..<blocks.endIndex : nil
        }
        for place in first..<blocks.endIndex {
            if place > first, joints[blocks[place].id] != nil { return first..<place }
            if covers(blocks[place]), place >= through { return first..<(place + 1) }
        }
        return exhausted ? first..<blocks.endIndex : nil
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

    private static func openingPage(_ saved: Saved, input: TranscriptPressInput<Row>) -> Printed? {
        guard saved.complete || saved.opening == (input.openingLine?.marker ?? input.openingAt) else { return nil }
        let printed = saved.value
        guard let range = openingRange(printed.paragraphs.lazy.map(\.block), input: input, joints: printed.joints,
                                       exhausted: saved.complete) else { return nil }
        var page = printed
        page.paragraphs = Array(printed.paragraphs[range])
        page.joints = openingJoints(page.paragraphs, of: printed.joints, input: input)
        page.tail = nil
        if let format = page.format { page.index(format) }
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
