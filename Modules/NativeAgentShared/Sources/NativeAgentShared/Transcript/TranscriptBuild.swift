import Foundation
// Blueprint: | `TranscriptBuild.swift` | Content-keyed conversation blocks for the press and phone, a shown view standing under the row that holds it (the run of tool rows that showed it, or a contact's message), the last showing of a pane there only, where a spoken answer was cut short, the time above what is drawn after an hour of nothing drawn, the first block after each place where rows are missing, the things the agent showed standing at their place between the reply's paragraphs, the settings a run changed as one block where the door draws their rows (`settingRows`, the Mac), and the blocks of a message the window drew before the body saved it |

public struct TranscriptThread<Row: TranscriptRow> {
    public var groups: [TranscriptGroup<Row>]
    public var face: (Row) -> TranscriptRowFace
    public var cards: (String) -> [String]
    public var faceEpoch: String
    public var livePieces: [String: [TranscriptPiece]]
    public var door: TranscriptDoor

    public init(groups: [TranscriptGroup<Row>], face: @escaping (Row) -> TranscriptRowFace,
                cards: @escaping (String) -> [String] = { _ in [] },
                faceEpoch: String = "", livePieces: [String: [TranscriptPiece]] = [:],
                door: TranscriptDoor = TranscriptDoor()) {
        (self.groups, self.face, self.cards) = (groups, face, cards)
        (self.faceEpoch, self.door) = (faceEpoch, door)
        self.livePieces = livePieces
    }
}

public struct TranscriptDoor: Equatable, Sendable {
    public struct Live: Equatable, Sendable {
        public var rowID: String
        public var waiting: String
        public init(rowID: String, waiting: String) { (self.rowID, self.waiting) = (rowID, waiting) }
    }

    public var leading: [TranscriptBlock]
    public var after: [String: [TranscriptBlock]]
    public var trailing: [TranscriptBlock]
    public var live: Live?
    public var said: [String: Said]
    public var settingRows: Bool
    public var apart: [String: TranscriptJoint] = [:]

    public struct Said: Equatable, Sendable {
        public var open: [OpenWords]
        public var answers: InHand?
        public init(open: [OpenWords] = [], answers: InHand? = nil) { (self.open, self.answers) = (open, answers) }
    }

    public init(leading: [TranscriptBlock] = [], after: [String: [TranscriptBlock]] = [:], trailing: [TranscriptBlock] = [], live: Live? = nil,
                said: [String: Said] = [:], settingRows: Bool = false) {
        (self.leading, self.after, self.trailing, self.live, self.said) = (leading, after, trailing, live, said)
        self.settingRows = settingRows
    }
}

public enum TranscriptBuilder {
    public static func build<Row>(_ thread: TranscriptThread<Row>, cache: TranscriptBuildCache<Row>) -> TranscriptDocument {
        let groups = thread.groups
        let hosts = TranscriptGrouping.cardHosts(groups)
        let relocated = Set(hosts.values.joined())
        let views = viewsByRow(groups)
        let standing = standing(groups, thread: thread, cache: cache)
        let ends = HeardTo.ends(groups)
        var blocks = thread.door.leading
        blocks.reserveCapacity(blocks.count + groups.count * 2)
        var lastDrawn: Date?, joints: [String: TranscriptJoint] = [:], joint: TranscriptJoint?
        for (index, group) in groups.enumerated() {
            if let apart = group.messages.first.flatMap({ thread.door.apart[$0.id] }) { (joint, lastDrawn) = (apart, nil) }
            let place = joint?.start == 0 ? 0 : blocks.count
            let drawn = cache.blocks(group, slots: slots(group, hosts: hosts, relocated: relocated, cards: thread.cards, views: views),
                                     standing: standing[group.id] ?? [], heard: ends[index] ?? [], thread: thread)
            let drawnIDs = group.messages.count > 1 ? Set(drawn.lazy.map(\.messageID)) : nil
            let rows = group.messages.lazy.filter { row in
                thread.door.after[row.id] != nil || (drawnIDs?.contains(row.id) ?? drawn.contains { $0.messageID == row.id })
            }
            let first = rows.first.flatMap { UserDisplayFormatters.parseISOTimestamp($0.createdAt) }
            if let first, let lastDrawn, first.timeIntervalSince(lastDrawn) > TranscriptGrouping.quietGap {
                blocks.append(gapBlock(group.id, first))
            }
            let last = group.messages.count == 1 ? first : rows.last.flatMap { UserDisplayFormatters.parseISOTimestamp($0.createdAt) }
            lastDrawn = last ?? lastDrawn
            blocks += drawn
            if !thread.door.after.isEmpty {
                for row in group.messages { if let after = thread.door.after[row.id] { blocks += after } }
            }
            if let apart = joint, place < blocks.count { (joints[blocks[place].id], joint) = (apart, nil) }
        }
        if let joint { joints[""] = joint }
        blocks += thread.door.trailing
        for index in blocks.indices where index == 0 || joints[blocks[index].id] == nil {
            blocks[index].lead = lead(for: blocks[index], after: index > 0 ? blocks[index - 1] : nil)
        }
        cache.trim(retaining: groups)
        return TranscriptDocument(blocks: blocks, joints: joints)
    }

    public static func sentBlocks(messageID: String, text: String, attachmentTypes: [String], inHand: InHand?, after previous: TranscriptBlock?) -> [TranscriptBlock] {
        var metadata = ChatMessageMetadata()
        metadata.attachments = attachmentTypes.enumerated().map { index, type in
            PersistedAttachment(id: String(index), type: type, mime: "", name: nil, byteSize: 0)
        }
        metadata.inHand = inHand
        let row = ChatMessageRecord(id: messageID, sessionId: nil, role: "user", content: text, createdAt: "", runId: nil, source: nil,
                                    metadata: metadata)
        var blocks = rowBlocks(row, face: TranscriptRowFace(seat: .right), slots: [], live: nil, prepared: nil, spells: true)
        for index in blocks.indices {
            blocks[index].lead = lead(for: blocks[index], after: index > 0 ? blocks[index - 1] : previous)
        }
        return blocks
    }

    static func lead(for block: TranscriptBlock, after previous: TranscriptBlock?) -> TranscriptBlock.Lead {
        guard let previous else { return .none }
        guard block.lead == .message, block.role == "assistant" else { return block.lead }
        switch previous.kind {
        case .foldHeadline, .foldDetail, .change, .attachment(.shown), .attachment(.settings):
            return .paragraph
        default:
            return block.lead
        }
    }


    static func standing<Row>(_ groups: [TranscriptGroup<Row>], thread: TranscriptThread<Row>, cache: TranscriptBuildCache<Row>) -> [String: [[Int]]] {
        var standing: [String: [[Int]]] = [:]
        var turn: [(group: String, steps: [[TranscriptChange]])] = []
        var run: String?
        func settle(running: Bool) {
            for (kept, run) in zip(TranscriptChange.standing(turn.map(\.steps), running: running), turn) { standing[run.group] = kept }
            turn = []
        }
        for group in groups {
            if group.isToolGroup {
                if let next = group.messages.first?.runId, next != run {
                    settle(running: false)
                    run = next
                }
                let steps = cache.changes(group, thread: thread)
                if steps.contains(where: { !$0.isEmpty }) { turn.append((group.id, steps)) }
            } else if group.messages.first?.role == "user" { settle(running: false) }
        }
        settle(running: thread.door.live != nil)
        return standing
    }

    static func slots(_ group: TranscriptGroup<some TranscriptRow>, hosts: [String: [String]], relocated: Set<String>,
                      cards: (String) -> [String], views: [String: [ShownView]]) -> [TranscriptCardSlot] {
        let rowIDs: [String]
        if !group.isToolGroup {
            rowIDs = group.messages.first.map { (hosts[$0.id] ?? []) + (views[$0.id] == nil ? [] : [$0.id]) } ?? []
        } else if group.messages.count == 1, group.messages[0].standsAlone {
            rowIDs = [group.messages[0].id]
        } else {
            rowIDs = group.messages.map(\.id).filter { !relocated.contains($0) }
        }
        let shown = rowIDs.flatMap { views[$0] ?? [] }
        let last = Dictionary(shown.map { ($0.pane, $0.showing) }, uniquingKeysWith: { _, later in later })
        return rowIDs.compactMap { rowID in
            let ids = cards(rowID), held = (views[rowID] ?? []).filter { last[$0.pane] == $0.showing }
            return ids.isEmpty && held.isEmpty ? nil : TranscriptCardSlot(rowID: rowID, cardIDs: ids, views: held)
        }
    }

    static func viewsByRow<Row: TranscriptRow>(_ groups: [TranscriptGroup<Row>]) -> [String: [ShownView]] {
        var views: [String: [ShownView]] = [:]
        for group in groups {
            for row in group.messages { if let shown = row.metadata?.views, !shown.isEmpty { views[row.id] = shown } }
        }
        return views
    }

    static func gapBlock(_ groupID: String, _ date: Date) -> TranscriptBlock {
        TranscriptBlock(id: "gap-" + groupID, messageID: "gap-" + groupID, role: "system", kind: .gap(date), source: "", lead: .gap,
                        foldGroup: nil)
    }

    static func cardBlocks(_ slots: [TranscriptCardSlot]) -> [TranscriptBlock] {
        slots.flatMap { slot in
            slot.cardIDs.enumerated().map { index, cardID in
                TranscriptBlock(id: TranscriptBlockID.card(cardID), messageID: slot.rowID, role: "system", kind: .attachment(.card(rowID: slot.rowID, cardID: cardID)),
                                source: "", lead: index == 0 ? .message : .paragraph, foldGroup: nil)
            } + slot.views.map { view in
                TranscriptBlock(id: TranscriptBlockID.view(view.showing), messageID: slot.rowID, role: "tool",
                                kind: .attachment(.view(rowID: slot.rowID, view: view)), source: "", lead: .paragraph, foldGroup: nil)
            }
        }
    }


    static func rowBlocks(_ row: some TranscriptRow, face: TranscriptRowFace, slots: [TranscriptCardSlot],
                          live: TranscriptDoor.Live?, prepared: [TranscriptPiece]?, answers: InHand? = nil, spells: Bool = false) -> [TranscriptBlock] {
        let id = row.id
        let role = row.role
        let text = WordlessMessage.spoken(face.words ?? row.content, attached: row.metadata?.attachments?.isEmpty == false)
        if face.seat == .envelope {
            return TranscriptDocument.stamp([TranscriptPiece(kind: .attachment(.envelope(messageID: id)), source: text)], messageID: id, role: role,
                                            lead: .message) + cardBlocks(slots)
        }
        var out: [TranscriptBlock] = []
        if role == "user", var held = row.metadata?.inHand {
            (held.told, held.words) = (nil, nil)
            out.append(TranscriptBlock(id: TranscriptBlockID.hand(id), messageID: id, role: role, kind: .hand(held), source: held.shown,
                                       lead: .message, foldGroup: nil))
        }
        if role == "assistant", let answers {
            out.append(TranscriptBlock(id: TranscriptBlockID.hand(id), messageID: id, role: role, kind: .hand(answers), source: answers.shown,
                                       lead: .message, foldGroup: nil))
        }
        let attachments = row.metadata?.attachments ?? []
        let unplaced = [TranscriptAttachmentKind.image, .voice, .file].flatMap { kind in
            attachments.indices.filter { attachments[$0].wordsBefore == nil && TranscriptAttachmentKind(type: attachments[$0].type) == kind }
        }
        let placed = attachments.indices.filter { attachments[$0].wordsBefore != nil }
        let isSpoken = unplaced.contains { TranscriptAttachmentKind(type: attachments[$0].type) == .voice }
        for var block in shownBlocks(unplaced, of: attachments, messageID: id, role: role) {
            block.lead = out.isEmpty ? .message : .paragraph
            out.append(block)
        }

        let lead: TranscriptBlock.Lead = switch out.last?.kind {
        case nil: .message
        case .hand?: .detail
        default: .paragraph
        }
        let readable = TranscriptGrouping.readableText(text)
        let hasWords = readable.contains { !$0.isWhitespace }
        if let live, live.rowID == id, !hasWords, prepared?.isEmpty != false {
            for var block in shownBlocks(placed, of: attachments, messageID: id, role: role) {
                block.lead = out.isEmpty ? .message : .paragraph
                out.append(block)
            }
            out.append(TranscriptBlock(id: TranscriptBlockID.words(id, 0), messageID: id, role: role,
                                       kind: .reply(runs: [TranscriptRun(text: TranscriptDocument.lineBreaks(live.waiting))], ink: .quiet),
                                       source: "", lead: placed.isEmpty ? lead : .paragraph, foldGroup: nil))
            return out + cardBlocks(slots)
        }
        var pieces: [TranscriptPiece] = []
        if !isSpoken || spells, face.seat == .right {
            let runs = TranscriptDocument.flattened(TranscriptDocument.replyPieces(readable, ink: .primary, edge: false))
            if !runs.isEmpty {
                let tag = face.tag.map { TranscriptBlock.Tag(symbol: $0.symbol, label: $0.label, automated: $0.automated) }
                pieces.append(TranscriptPiece(kind: .user(runs: runs, tag: tag, note: face.line), source: text))
            }
        } else if !isSpoken {
            if let prepared { pieces = prepared }
            else { pieces = TranscriptDocument.replyPieces(readable, ink: face.quiet == true ? .quiet : .primary, edge: false) }
        }
        let passages = pieces.map(\.source)
        let label = face.seat == .left && !(pieces.isEmpty && attachments.isEmpty && out.isEmpty) ? face.label : nil
        if let label {
            pieces.insert(TranscriptPiece(kind: .reply(runs: [TranscriptRun(text: label, bold: true)], ink: .quiet), source: ""), at: 0)
        }
        var words = TranscriptDocument.stamp(pieces, messageID: id, role: role, lead: lead)
        if role == "assistant", live?.rowID != id, let saved = row.metadata?.answerEdge,
           row.metadata?.partial != true, row.metadata?.cancelled != true, row.metadata?.completionState == "completed",
           saved.matches(row.content), text == row.content, let last = words.indices.last,
           case .reply(let runs, .primary) = words[last].kind, runs.map(\.text).joined() == saved.edge.words {
            words[last].answerEdge = saved.edge
        }
        guard !placed.isEmpty else { return out + words + cardBlocks(slots) }
        let standing = Dictionary(grouping: placed) { index in
            TranscriptPlace.edge(of: attachments[index].wordsBefore ?? 0, in: passages) + (label == nil ? 0 : 1)
        }
        for edge in 0...words.count {
            let things = standing[edge] ?? []
            for var block in shownBlocks(things, of: attachments, messageID: id, role: role) {
                block.lead = out.isEmpty ? .message : .paragraph
                out.append(block)
            }
            guard edge < words.count else { break }
            var word = words[edge]
            if !things.isEmpty { word.lead = .paragraph }
            out.append(word)
        }
        return out + cardBlocks(slots)
    }

    static func shownBlocks(_ indices: [Int], of attachments: [PersistedAttachment], messageID: String, role: String) -> [TranscriptBlock] {
        var runs: [(kind: TranscriptAttachmentKind, first: Int, indices: [Int])] = []
        for index in indices {
            let kind = TranscriptAttachmentKind(type: attachments[index].type)
            if kind == .image, runs.last?.kind == .image { runs[runs.count - 1].indices.append(index) }
            else { runs.append((kind, index, [index])) }
        }
        return runs.map { run in
            let ref: TranscriptAttachmentRef = switch run.kind {
            case .image where run.indices.count > 1: .images(messageID: messageID, indices: run.indices)
            case .image: .image(messageID: messageID, index: run.first)
            case .voice: .voice(messageID: messageID, index: run.first)
            case .file: .file(messageID: messageID, index: run.first)
            }
            return TranscriptBlock(id: run.kind.blockID(messageID: messageID, index: run.first), messageID: messageID, role: role,
                                   kind: .attachment(ref), source: "", lead: .paragraph, foldGroup: nil)
        }
    }

    static func runBlocks<Row: TranscriptRow>(_ group: TranscriptGroup<Row>, slots: [TranscriptCardSlot], standing: [[Int]],
                                              changes: [[TranscriptChange]], thread: TranscriptThread<Row>) -> [TranscriptBlock] {
        if group.messages.count == 1, group.messages[0].standsAlone { return cardBlocks(slots) }
        var blocks: [TranscriptBlock] = [], settings: [TranscriptChange] = [], place: Int?
        for (row, (kept, changes)) in zip(group.messages, zip(standing, changes)) {
            for index in kept where changes[index].tile == nil {
                let change = changes[index]
                if thread.door.settingRows, change.setting != nil {
                    if place == nil {
                        place = blocks.count
                        blocks.append(TranscriptBlock(id: TranscriptBlockID.settings(row.id), messageID: row.id, role: "tool",
                                                      kind: .attachment(.settings([])), source: "", lead: blocks.isEmpty ? .message : .detail,
                                                      foldGroup: nil))
                    }
                    settings.append(change)
                    continue
                }
                blocks.append(TranscriptBlock(id: TranscriptBlockID.change(row.id, index), messageID: row.id, role: "tool", kind: .change(change),
                                              source: change.line, lead: blocks.isEmpty ? .message : .detail, foldGroup: nil))
            }
            let tiles = kept.compactMap { changes[$0].tile }
            guard !tiles.isEmpty else { continue }
            blocks.append(TranscriptBlock(id: TranscriptBlockID.shown(row.id), messageID: row.id, role: "tool",
                                          kind: .attachment(.shown(messageID: row.id, indices: tiles)), source: "",
                                          lead: blocks.isEmpty ? .message : .detail, foldGroup: nil))
        }
        if let place {
            blocks[place].kind = .attachment(.settings(settings))
            blocks[place].source = settings.map(\.line).joined(separator: "\n")
        }
        for row in group.messages where thread.face(row).asks == true {
            blocks.append(TranscriptBlock(id: TranscriptBlockID.approval(row.id), messageID: row.id, role: "system", kind: .attachment(.approval(rowID: row.id)),
                                          source: "", lead: .message, foldGroup: nil))
        }
        return blocks + cardBlocks(slots)
    }
}

public struct TranscriptCardSlot: Equatable, Sendable {
    public let rowID: String
    public let cardIDs: [String]
    public let views: [ShownView]
}

public final class TranscriptBuildCache<Row: TranscriptRow> {
    struct Entry {
        var rows: [Row]
        var slots: [TranscriptCardSlot]
        var faceEpoch: String
        var live: TranscriptDoor.Live?
        var livePieces: [TranscriptPiece]?
        var standing: [[Int]]
        var said: TranscriptDoor.Said?
        var heard: [HeardTo]
        var blocks: [TranscriptBlock]
    }

    struct Changes {
        var rows: [Row]
        var faceEpoch: String
        var steps: [[TranscriptChange]]
    }

    var entries: [String: Entry] = [:]
    var left: [String: Changes] = [:]
    let limit: Int

    public init(limit: Int = 4_096) { self.limit = limit }

    func changes(_ group: TranscriptGroup<Row>, thread: TranscriptThread<Row>) -> [[TranscriptChange]] {
        if let known = left[group.id], known.rows == group.messages, known.faceEpoch == thread.faceEpoch { return known.steps }
        let steps = group.messages.map { thread.face($0).changes ?? [] }
        left[group.id] = Changes(rows: group.messages, faceEpoch: thread.faceEpoch, steps: steps)
        return steps
    }

    func blocks(_ group: TranscriptGroup<Row>, slots: [TranscriptCardSlot], standing: [[Int]], heard: [HeardTo],
                thread: TranscriptThread<Row>) -> [TranscriptBlock] {
        let message = group.isToolGroup ? nil : group.messages.first?.id
        let live = thread.door.live.flatMap { $0.rowID == message ? $0 : nil }
        let prepared = message.flatMap { thread.livePieces[$0] }
        let said = message.flatMap { thread.door.said[$0] }
        if let entry = entries[group.id],
           entry.rows == group.messages,
           entry.slots == slots,
           entry.faceEpoch == thread.faceEpoch, entry.live == live, entry.livePieces == prepared,
           entry.standing == standing, entry.said == said, entry.heard == heard {
            return entry.blocks
        }
        var blocks: [TranscriptBlock] = []
        if group.isToolGroup {
            blocks += TranscriptBuilder.runBlocks(group, slots: slots, standing: standing, changes: changes(group, thread: thread), thread: thread)
        } else if let row = group.messages.first {
            let drawn = TranscriptBuilder.rowBlocks(row, face: thread.face(row), slots: slots, live: live, prepared: prepared, answers: said?.answers)
            blocks += HeardTo.marked(OpenWords.marked(drawn, with: said?.open ?? []), with: heard)
        }
        entries[group.id] = Entry(rows: group.messages, slots: slots,
                                  faceEpoch: thread.faceEpoch, live: live, livePieces: prepared, standing: standing,
                                  said: said, heard: heard, blocks: blocks)
        return blocks
    }

    func trim(retaining rows: [TranscriptGroup<Row>]) {
        guard entries.count > limit else { return }
        let groups = Set(rows.lazy.map(\.id))
        entries = entries.filter { groups.contains($0.key) }
        left = left.filter { groups.contains($0.key) }
    }
}
