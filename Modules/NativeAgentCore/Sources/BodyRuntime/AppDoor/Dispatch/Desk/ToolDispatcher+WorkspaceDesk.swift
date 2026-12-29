import Foundation
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `ToolDispatcher+WorkspaceDesk.swift` | Page Desk records, search hits, children, notes and links |

enum DeskPageRead {
    case changed(JSONValue)
    case item(DeskReading)
    case list(DeskReading, found: Bool)
    case queue(QueueList)
}

extension ToolDispatcher {
    static func workspaceDesk(desk: DeskCirculation, input: DeskReadArgs, handle: String?, query: String?, queueList: Bool, matches: [DeskItem]?,
                              noteHits: [String: DeskEntry.Excerpt], dataRoot: URL, reach: Reach, peerName: (String) -> String?) throws -> DeskPageRead {
        let now = Date()
        let state = desk.state
        let plans = desk.sequencingPlan(at: now)
        let selected = handle == nil ? nil : matches?.first
        if let selected, let start = input.detailOffset {
            return try detailPage(selected, start: start, version: input.detailVersion, state: state, plans: plans,
                                  dataRoot: dataRoot, reach: reach, peerName: peerName)
        }
        lazy var intentions = state.items.filter { $0.project == MyQueue.project && MyQueue.entry($0) != nil }
        let pageSize = reach.rows(input.limit, usual: 25, most: 100)
        var spent = 0
        let rowOffset = input.offset ?? 0, noteOffset = input.notesOffset ?? 0, refOffset = input.refsOffset ?? 0
        let rows: [DeskItem]
        if let selected { rows = plans.children[selected.handle] ?? [] }
        else if let matches { rows = matches }
        else { rows = desk.boardItems + intentions }
        let stale = input.sort.flatMap(ReadOrder.init) == .oldest
        let sorted = rows.sorted {
            if stale {
                return $0.updatedAt != $1.updatedAt ? $0.updatedAt < $1.updatedAt : $0.handle < $1.handle
            }
            if $0.status.isTerminal != $1.status.isTerminal { return !$0.status.isTerminal }
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            return $0.handle < $1.handle
        }
        let limit = reach.isCode ? input.limit : pageSize
        var base: [String: JSONValue] = [:]
        base["limit"] = limit.map { .int(Int64($0)) }
        base["sort"] = input.sort.map(JSONValue.string)
        base["updated_on"] = input.updatedOn.map(JSONValue.string)
        base["waiting_on_user"] = input.waitingOnUser.map(JSONValue.bool)
        if let selected { base["handle"] = .string(selected.handle) }
        else if let handle, !handle.isEmpty { base["handle"] = .string(handle) }
        else if let query, !query.isEmpty { base["query"] = .string(query) }
        let evidence = selected?.currentRefs ?? []
        func next(_ key: String, _ index: Int, of count: Int) -> DoorRead? {
            guard index < count else { return nil }
            var args = base
            for (list, end) in [("offset", sorted.count), ("notes_offset", selected?.notes.count ?? 0), ("refs_offset", evidence.count)] {
                args[list] = .int(Int64(list == key ? index : end))
            }
            return DoorRead(tool: "desk_read", arguments: args)
        }
        if queueList {
            let shown = try reach.told(sorted.dropFirst(rowOffset).prefix(pageSize).compactMap(MyQueue.entry), spent: &spent) { entry in
                MyQueueReady.row(entry, in: state, plan: plans.byHandle[entry.item.handle], at: now, dataRoot: dataRoot)
            }
            let end = rowOffset + shown.count
            return .queue(QueueList(items: shown, total: sorted.count, count: shown.count, hasMore: end < sorted.count,
                nextRead: next("offset", end, of: sorted.count), offset: rowOffset, limit: limit, meaning: """
                    MY QUEUE, one row per intention: its words, what it waits on and what brings it back. \
                    desk.read {handle:<id>} returns the step in record, with notes and linked_evidence alongside.
                    """))
        }
        var read = DeskReading(lastChange: state.generatedTs,
            meaning: "Live pages. Readiness covers Desk dependencies only. Records give no external verification or authority.")
        guard handle?.isEmpty != false || selected != nil else {
            read.detail = "No Desk record is numbered or titled \(handle ?? ""); app {page:\"desk\"} lists what is there."
            return .list(read, found: false)
        }
        let shown = try reach.told(sorted.dropFirst(rowOffset).prefix(pageSize), spent: &spent) { item in
            var row = DeskEntry(item, state: state, plans: plans, dataRoot: dataRoot, peerName: peerName, listed: true)
            row.matchingNote = noteHits[item.handle]
            if let query, let note = item.notes.last,
               item.project.caseInsensitiveCompare(query) == .orderedSame || item.title.caseInsensitiveCompare(query) == .orderedSame {
                row.latestRecordedNotes = [.init(note)]
            }
            return row
        }
        let shownEnd = rowOffset + shown.count
        read.offset = rowOffset
        read.limit = limit
        read.total = sorted.count
        read.count = shown.count
        read.hasMore = shownEnd < sorted.count
        read.nextRead = next("offset", shownEnd, of: sorted.count)
        guard let selected else {
            read.items = shown
            read.matchedCount = sorted.count
            read.liveItemCount = desk.boardItems.count
            read.topLevelItemCount = desk.boardItems.count { $0.parent == nil }
            read.openIntentionCount = intentions.count
            read.boardCounts = desk.boardCountSummary
            read.countScope = "Board counts include closed items. Intentions are open. total covers this list without archives."
            return .list(read, found: true)
        }
        read.children = shown
        var record = DeskEntry(selected, state: state, plans: plans, dataRoot: dataRoot, peerName: peerName, listed: false)
        let linked = try reach.told(evidence.dropFirst(refOffset).prefix(pageSize), spent: &spent) { DeskLink($0, whole: reach.isCode) }
        let links = evidence.dropFirst(refOffset).prefix(linked.count)
        if let index = evidence.lastIndex(where: { $0.kind.token == "step" }) {
            let ref = evidence[index]
            record.stepRef = ref.refId
            if !links.indices.contains(index), case .step(let step) = ref.kind, let heard = step.heardIn {
                record.heardIn = .init(sessionID: heard.session, turnID: heard.turn)
            }
        }
        record.storedStatus = selected.status.rawValue
        record.blockedOn = selected.blockedOn
        read.record = record
        func noteEnd(_ text: String) -> String.Index {
            reach.isCode || text.utf8.count <= 4_000 ? text.endIndex : text.prefix(4_000).endIndex
        }
        let stretches = Self.stretches(selected.notes.reversed().dropFirst(noteOffset), most: pageSize, whole: reach.isCode)
        let notes = try reach.told(stretches, spent: &spent) { stretch in
            let note = stretch.newest, end = noteEnd(note.text), more = stretch.count - 1
            return DeskNoteEntry(timestamp: note.ts, text: String(note.text[..<end]), author: note.author, truncated: end < note.text.endIndex,
                                 repeats: more > 0 ? more : nil, repeatsSince: more > 0 ? stretch.oldest : nil)
        }
        let noteRows = stretches.prefix(notes.count).reduce(0) { $0 + $1.count }
        read.notes = notes
        if selected.notes.contains(where: { noteEnd($0.text) < $0.text.endIndex }) {
            read.wholeRecord = "desk.read with this handle and detail_offset 0 reads the record whole, clipped notes included"
        }
        read.noteCount = selected.notes.count
        read.notesOffset = noteOffset
        read.nextNotes = next("notes_offset", noteOffset + noteRows, of: selected.notes.count)
        read.notesHasMore = read.nextNotes != nil
        read.linkedEvidence = linked
        read.linkedEvidenceCount = evidence.count
        read.nextLinks = next("refs_offset", refOffset + linked.count, of: evidence.count)
        read.linksHasMore = read.nextLinks != nil
        if evidence.count < selected.refs.count {
            read.earlierSteps = "Earlier revisions of this step left out: \(selected.refs.count - evidence.count). "
                + "desk.read with this handle and detail_offset 0 reads them in the whole record"
        }
        let pieces = DeskPiece.refsOnTable(for: selected).compactMap { ref -> DeskReading.Laid? in
            guard let made = DeskPiece.makeRef(ref), case .url(_, let title) = ref.kind else { return nil }
            return .init(makeRef: made, title: title, read: "make.read {\"ref\":\"\(made)\"} gives its file path and versions",
                newVersion: "make.add {\"ref\":\"\(made)\"} with path (a file) or content (its words; omit name to keep the file type) "
                    + "lays a new version over the one you read, or over of:<its number>; the Desk shows it by itself")
        }
        read.onTheTable = pieces.isEmpty ? nil : pieces
        return .list(read, found: true)
    }

    private static func detailPage(_ selected: DeskItem, start: Int, version requested: String?, state: DeskState,
                                   plans: DeskSequencing.Plan, dataRoot: URL, reach: Reach, peerName: (String) -> String?) throws -> DeskPageRead {
        let text = try DeskPage.renderRecord(selected, in: state, plans: plans, dataRoot: dataRoot, peerName: peerName)
        let version = SHA256Hex.of(Data(text.utf8))
        if start > 0, requested != version {
            return .changed(.object(["status": .string("record_changed"), "handle": .string(selected.handle),
                "message": .string("The recorded work changed; reopen its complete record to read the current version.")]))
        }
        let window = reach.isCode ? reach.room / 2 : 12_000
        let lower = text.index(text.startIndex, offsetBy: start, limitedBy: text.endIndex) ?? text.endIndex
        let upper = text.index(lower, offsetBy: window, limitedBy: text.endIndex) ?? text.endIndex
        var read = DeskReading()
        read.record = DeskEntry(selected, state: state, plans: plans, dataRoot: dataRoot, peerName: peerName, listed: false)
        read.detailText = String(text[lower..<upper])
        read.detailOffset = start
        read.detailVersion = version
        read.hasMoreDetails = upper < text.endIndex
        read.nextDetailOffset = upper < text.endIndex ? start + window : nil
        read.meaning = "Recorded work. Readiness covers Desk dependencies only. No external verification or authority."
        return .item(read)
    }

    private static func stretches(_ notes: some Sequence<DeskNote>, most: Int, whole: Bool) -> [(newest: DeskNote, oldest: String, count: Int)] {
        func said(_ note: DeskNote) -> String? {
            guard !whole, note.carriedOccurrence != nil else { return nil }
            if let time = note.text.prefixMatch(of: #/^Ran (?:[1-9]|1[0-2]):[0-5][0-9][ \u{202F}](?:AM|PM): /#) {
                return "Ran " + note.text[time.range.upperBound...]
            }
            guard let time = note.text.prefixMatch(of: /^(Said|Filed) (?:(?:Sun|Mon|Tue|Wed|Thu|Fri|Sat) (?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) (?:[1-9]|[12][0-9]|3[01]) )?at (?:[01][0-9]|2[0-3]):[0-5][0-9]: "/),
                  note.text.hasSuffix("\"") else { return nil }
            return String(time.1) + " " + note.text[time.range.upperBound...]
        }
        var stretches: [(newest: DeskNote, oldest: String, count: Int)] = [], last: String?
        for note in notes {
            let words = said(note)
            if let words, let last, words.utf8.elementsEqual(last.utf8) {
                stretches[stretches.count - 1].count += 1
                stretches[stretches.count - 1].oldest = note.ts
                continue
            }
            guard stretches.count < most else { break }
            stretches.append((note, note.ts, 1))
            last = words
        }
        return stretches
    }
}
