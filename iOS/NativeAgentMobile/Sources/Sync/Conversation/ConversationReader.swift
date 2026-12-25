import Foundation
import NativeAgentShared
// Blueprint: | `ConversationReader.swift` | Reads the phone's own store off the main thread: the live end and a page around a named message, joined where they meet, the spoken question and its answer, the list, whether the Mac said no conversation exists yet, a search, a file and the last few trips |

actor ConversationReader {
    struct Index: Sendable {
        var sessions: [ChatSession] = []
        var navigation: ChatSessionNavigation?
        var saysNoneExists = false
    }

    let store: ZoneStore
    private let secret: Data
    private var pieces: [String: [String: ConversationPiece]] = [:]

    init(url: URL, secret: Data) throws {
        store = try ZoneStore(url)
        self.secret = secret
    }

    struct Place: Sendable, Equatable {
        let name: String
        let before: Int
        let from: Int
    }

    struct Pages: Sendable {
        var live: ConversationRoom
        var reading: ConversationRoom?
        var anchor: Place?
        var spoken: ConversationRoom?
    }

    func pages(_ session: String, last count: Int, around place: Place?, keeping history: ConversationRoom?,
               question: (id: String, reader: String)?) -> Pages {
        let known = pieces[session] ?? [:]
        var next: [String: ConversationPiece] = [:]
        func read(_ thing: ZoneThing) throws -> ConversationPiece? {
            let cached = next[thing.name] ?? known[thing.name]
            let piece = try cached.flatMap { $0.seal == thing.seal ? $0 : nil } ?? ConversationPiece(reading: thing, secret: secret)
            next[thing.name] = piece
            return piece
        }
        var pages = Self.pages(session, last: count, around: place, keeping: history, in: store, read)
        if let question, pages.live.hasOlder {
            do { pages.spoken = try spoken(question, in: session, beyond: pages.live, pageSize: count, read) }
            catch { pages.spoken = ConversationRoom(readError: "I couldn’t read the answer on this iPhone.") }
        }
        pieces[session] = next
        return pages
    }

    private func spoken(_ question: (id: String, reader: String), in session: String, beyond live: ConversationRoom,
                        pageSize: Int, _ read: (ZoneThing) throws -> ConversationPiece?) throws -> ConversationRoom {
        var found: [ConversationPiece] = []
        func named(_ id: String) throws -> ConversationPiece? {
            guard let thing = try store.thing(ZoneName.message(id, in: session)), thing.session == session else { return nil }
            return try read(thing)
        }
        func ask(_ id: String) throws -> ConversationRoom.Asked? {
            if let asked = live.asked[id] { return asked }
            guard let piece = try named(id) else { return nil }
            found.append(piece)
            return piece.asked
        }
        let original = try ask(question.id)
        let run = original?.joined ?? question.reader
        let reader = run == question.id ? original : try ask(run)
        if reader?.ending == nil, live.answer(to: run) == nil, !live.growing.values.contains(where: { $0.run == run }) {
            if let answer = try named(ZoneName.answer(to: run).uuidString) {
                found.append(answer)
            } else if let first = live.firstName,
                      let end = try store.ordinal(of: first, in: session),
                      var start = try store.ordinal(of: ZoneName.message(question.id, in: session), in: session) {
                search: while start < end {
                    let batch = try store.messages(in: session, from: start, first: pageSize)
                    for thing in batch where thing.pen == .agent {
                        guard (try? thing.read(ZoneMessage.self).row?.runId) == run, let answer = try read(thing),
                              answer.messages.contains(where: { $0.isTerminalReply || $0.isStreaming }) else { continue }
                        found.append(answer)
                        break search
                    }
                    guard let last = batch.last, let ordinal = try store.ordinal(of: last.name, in: session), ordinal >= start else { break }
                    start = ordinal.nextUp
                }
            }
        }
        return ConversationRoom(found, hasOlder: true)
    }

    nonisolated static func pages(_ session: String, last count: Int, around place: Place?, keeping history: ConversationRoom? = nil, in store: ZoneStore,
                                  _ piece: (ZoneThing) throws -> ConversationPiece?) -> Pages {
        func room(_ things: ArraySlice<ZoneThing>, older: Bool, newer: Bool = false) -> ConversationRoom {
            var incomplete = false
            let pieces = things.compactMap { thing -> ConversationPiece? in
                do {
                    guard var current = try piece(thing) else { return nil }
                    if var ask = current.record?.face?.answers, let source = ask.session {
                        let name = ZoneName.message(ask.message, in: source)
                        if let saved = try? store.thing(name), saved.session == source, saved.pen == .agent,
                           let original = try? piece(saved)?.record, original.role == "user", original.id == ask.message,
                           let words = original.content.trimmedNonEmpty {
                            ask.line = InHand.line(words)
                        } else { ask.line = "" }
                        current.record?.face?.answers = ask
                    }
                    return current
                } catch { incomplete = true; return nil }
            }
            var room = ConversationRoom(pieces, hasOlder: older)
            room.hasNewer = newer
            room.firstName = things.first?.name
            room.lastName = things.last?.name
            if incomplete { room.readError = "I couldn’t read every message in this conversation." }
            return room
        }
        var pages = Pages(live: ConversationRoom())
        do {
            let tail = try store.messages(in: session, last: count + 1)
            let live = tail.suffix(count)
            pages.live = room(live, older: tail.count > count)
            guard var place else { return pages }
            var ordinal = try store.ordinal(of: place.name, in: session)
            if ordinal == nil, let history {
                let names = history.messages.map { ZoneName.message($0.id.uuidString, in: session) }
                let at = names.firstIndex(of: place.name) ?? names.count / 2
                for index in names.indices.sorted(by: { abs($0 - at) < abs($1 - at) }) {
                    guard let found = try store.ordinal(of: names[index], in: session) else { continue }
                    place = Place(name: names[index], before: place.before, from: place.from)
                    ordinal = found
                    break
                }
            }
            guard let anchor = ordinal else { return pages }
            let before = try store.messages(in: session, before: anchor, last: place.before + 1)
            let after = try store.messages(in: session, from: anchor, first: place.from + 1)
            var page = Array(before.suffix(place.before))
            page += after.prefix(place.from)
            guard page.contains(where: { $0.name == place.name }) else { throw CocoaError(.fileReadUnknown) }
            let overlap = live.firstIndex { $0.name == page.last?.name }
            if let overlap { page += live[live.index(after: overlap)...] }
            pages.reading = room(page[...], older: before.count > place.before, newer: overlap == nil && after.count > place.from)
            pages.anchor = place
            return pages
        } catch {
            pages.live.readError = "I couldn’t read this conversation: \(error.localizedDescription)"
            return pages
        }
    }

    func index() -> Index { Self.index(in: store, secret: secret) }

    nonisolated static func index(in store: ZoneStore, secret: Data) -> Index {
        let kept = try? store.things(.conversation)
        let sessions = (kept ?? []).compactMap { thing -> ChatSession? in
            guard thing.pen == .agent, thing.isSealed(with: secret) else { return nil }
            return try? thing.read(ZoneConversation.self).session
        }.sorted { recency($0) > recency($1) }
        var index = Index(sessions: sessions)
        guard let thing = try? store.thing(ZoneName.order), thing.pen == .agent, thing.isSealed(with: secret),
              let order = try? thing.read(ZoneOrder.self) else { return index }
        let known = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }), pinned = Set(order.pinned)
        index.navigation = ChatSessionNavigation(rows: order.rows.compactMap { id in
            known[id].map { .init(session: $0, isPinned: pinned.contains(id), isAnchor: id == order.anchor?.cleanSessionId) }
        }, pinnedSessionIDs: order.pinned, anchor: order.anchor)
        let isReadWhole = (try? store.isWhole) == true && kept?.count == sessions.count
            && order.rows.allSatisfy { known[$0] != nil }
        index.saysNoneExists = isReadWhole && order.anchor == nil
            && sessions.allSatisfy { $0.isWorkingConversation == true || $0.messageCount == 0 }
        return index
    }

    private nonisolated static func recency(_ session: ChatSession) -> String {
        session.lastMessageAt ?? session.updatedAt ?? session.createdAt
    }

    func search(_ words: FindWords, before place: ZoneStore.SearchPlace?, inbox: PartFace?) async throws -> ShelfPage {
        let current = MobileTranscriptInbox(inbox)
        var page = ShelfPage(next: place)
        let zone = ZoneName.zone(pairing: secret)
        repeat {
            try Task.checkCancellation()
            let batch = try store.search(words, before: page.next)
            var texts: [ZoneStore.SearchText] = []
            for thing in batch.records {
                try Task.checkCancellation()
                do {
                    let piece = try ConversationPiece(reading: thing, secret: secret)
                    let lines = try ShelfLine.lines(piece, in: thing, zone: zone, inbox: current)
                    if batch.unindexed.contains(thing.name), !lines.contains(where: \.readsInbox) {
                        texts.append(.init(thing, words: lines.map(\.text), files: lines.flatMap(\.names)))
                    }
                    for line in lines { page.hits += line.hits(words) }
                } catch { page.incomplete = true }
            }
            try store.index(texts)
            page.next = batch.next
            await Task.yield()
        } while page.next != nil && page.hits.count < 30
        return page
    }

    func marked(_ id: String, of message: String, in session: String) -> ChatAttachmentSummary? {
        let name = ZoneName.message(message, in: session)
        guard let thing = try? store.thing(name), thing.session == session,
              let piece = ConversationPiece(thing, secret: secret),
              let row = piece.messages.first(where: { $0.id.uuidString == message }) else { return nil }
        let matches = row.attachments.filter { $0.id == id }
        return matches.count == 1 ? matches.first : nil
    }

    func file(_ attachment: String, of message: String, in session: String) -> ConversationFile? {
        let name = ZoneName.message(message, in: session)
        guard let thing = try? store.thing(name), thing.isSealed(with: secret),
              let files = try? thing.read(ZoneMessage.self).files else { return nil }
        return ConversationFile(attachment, in: files, record: name)
    }

    func drew(_ replies: Set<String>, ended: Set<String>, in session: String, bookmark: String?, at: Date) throws {
        try store.drew(replies, ended: ended, in: session, bookmark: bookmark, at: at)
    }

    func forgetRead(in session: String) throws { try store.forgetRead(in: session) }

    func trips(last count: Int) -> [ConversationTrip] {
        let drawn = Dictionary(((try? store.drawn()) ?? []).map { ($0.message, $0.at) }, uniquingKeysWith: { first, _ in first })
        return ((try? store.pressed(last: count)) ?? []).compactMap { thing in
            guard thing.isSealed(with: secret), let session = thing.session, let asked = try? thing.read(ZoneMessage.self), asked.withdrawn != true,
                  let id = thing.name.split(separator: ".").last.map(String.init), let pressed = asked.times.pressed else { return nil }
            let answer = try? store.thing(ZoneName.message(ZoneName.answer(to: id).uuidString, in: session))?.read(ZoneMessage.self).times
            return ConversationTrip(id: id, pressed: pressed, saved: asked.times.saved, taken: asked.times.taken,
                                    firstWord: answer?.firstWord, finished: answer?.finished ?? asked.times.finished, drawn: drawn[ZoneName.answer(to: id).uuidString] ?? drawn[id])
        }
    }
}
