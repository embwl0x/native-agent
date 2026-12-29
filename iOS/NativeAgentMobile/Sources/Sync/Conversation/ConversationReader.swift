import Foundation
import UIKit
import NativeAgentShared
// Blueprint: | `ConversationReader.swift` | The saved index, pages, answers by question, search, files and trips |

actor ConversationReader {
    struct Index: Sendable {
        var sessions: [ChatSession] = []
        var navigation: ChatSessionNavigation?
        var saysNoneExists = false
    }

    let store: ZoneStore
    private let secret: Data

    init(store: ZoneStore, secret: Data) {
        self.store = store
        self.secret = secret
    }

    struct Place: Sendable, Equatable {
        let name: String
        let before: Int
        let from: Int
    }

    struct Verified: Sendable {
        let stamp: ZoneStore.MessageStamp
        let piece: ConversationPiece?
    }

    struct Pages: Sendable {
        var live: ConversationRoom
        var pieces: [String: Verified] = [:]
        var reading: ConversationRoom?
        var anchor: Place?
        var spoken: ConversationRoom?

        mutating func read(_ thing: ZoneThing, secret: Data, known: [String: Verified]) throws -> ConversationPiece? {
            let stamp = ZoneStore.MessageStamp(thing)
            if let cached = pieces[thing.name] ?? known[thing.name], cached.stamp == stamp {
                pieces[thing.name] = cached
                return cached.piece
            }
            let piece = try ConversationPiece(reading: thing, secret: secret)
            pieces[thing.name] = Verified(stamp: stamp, piece: piece)
            return piece
        }
    }

    func pages(_ session: String, last count: Int, around place: Place?, keeping history: ConversationRoom?,
               known: [String: Verified], question: (id: String, reader: String)?) -> Pages {
        var pages = Self.pages(session, last: count, around: place, keeping: history, in: store, secret: secret, known: known)
        if let question, pages.live.hasOlder {
            do {
                let spoken = try spoken(question, in: session, beyond: pages.live, pageSize: count) { thing in
                    try pages.read(thing, secret: secret, known: known)
                }
                pages.spoken = spoken
            } catch { pages.spoken = ConversationRoom(readError: "I couldn’t read the answer on this \(PhoneDevice.name).") }
        }
        return pages
    }

    struct Exchange: Sendable {
        let ending: ZoneMessage.Ending?
        let reply: ChatMessage?
    }

    func terminalAnswer(to id: String, in session: String, pageSize: Int) throws -> Exchange? {
        let question = try resolve((id, id), in: session, live: nil) { try ConversationPiece(reading: $0, secret: secret) }
        guard question.original != nil else { return nil }
        let reply = try answer(to: question.run, in: session, from: question.run, before: nil, newestFirst: true,
                               pageSize: pageSize, read: { ConversationPiece($0, secret: secret) }) { $0.isTerminalReply }
        return Exchange(ending: question.reader?.ending, reply: reply?.message)
    }

    private func spoken(_ question: (id: String, reader: String), in session: String, beyond live: ConversationRoom,
                        pageSize: Int, _ read: (ZoneThing) throws -> ConversationPiece?) throws -> ConversationRoom {
        let resolved = try resolve(question, in: session, live: live, read)
        var found = resolved.pieces
        let run = resolved.run
        if resolved.reader?.ending == nil, live.answer(to: run) == nil, !live.growing.values.contains(where: { $0.run == run }),
           let reply = try answer(to: run, in: session, from: question.id, before: live.firstName, newestFirst: false,
                                  pageSize: pageSize, read: read, accepting: { $0.isTerminalReply || $0.isStreaming }) {
            found.append(reply.piece)
        }
        return ConversationRoom(found, hasOlder: true)
    }

    private func resolve(_ question: (id: String, reader: String), in session: String, live: ConversationRoom?,
                         _ read: (ZoneThing) throws -> ConversationPiece?) throws
        -> (original: ConversationRoom.Asked?, run: String, reader: ConversationRoom.Asked?, pieces: [ConversationPiece]) {
        var found: [ConversationPiece] = []
        func ask(_ id: String) throws -> ConversationRoom.Asked? {
            if let asked = live?.asked[id] { return asked }
            guard let thing = try store.displayThing(ZoneName.message(id, in: session)), thing.session == session,
                  let piece = try read(thing) else { return nil }
            if live != nil { found.append(piece) }
            return piece.asked
        }
        let original = try ask(question.id)
        var run = original?.joined ?? question.reader
        var reader = run == question.id ? original : try ask(run)
        if live == nil {
            var seen: Set<String> = [question.id]
            while let next = reader?.joined, next != run {
                guard seen.insert(run).inserted else { throw CocoaError(.fileReadCorruptFile) }
                run = next
                reader = try ask(run)
            }
        }
        return (original, run, reader, found)
    }

    private func answer(to run: String, in session: String, from anchor: String, before first: String?, newestFirst: Bool,
                        pageSize: Int, read: (ZoneThing) throws -> ConversationPiece?, accepting: (ChatMessage) -> Bool) throws
        -> (piece: ConversationPiece, message: ChatMessage)? {
        func match(_ thing: ZoneThing) throws -> (piece: ConversationPiece, message: ChatMessage)? {
            guard thing.session == session, thing.pen == .agent, (try? thing.read(ZoneMessage.self).row?.runId) == run,
                  let piece = try read(thing), let message = piece.messages.last(where: {
                      $0.runId == run && ($0.isStreaming || piece.record != nil) && accepting($0)
                  }) else { return nil }
            return (piece, message)
        }
        if let named = try store.displayThing(ZoneName.message(ZoneName.answer(to: run).uuidString, in: session)),
           let reply = try match(named) { return reply }
        guard let start = try store.ordinal(of: ZoneName.message(anchor, in: session), in: session) else { return nil }
        let end: Double
        if let first {
            guard let ordinal = try store.ordinal(of: first, in: session) else { return nil }
            end = ordinal
        } else { end = .greatestFiniteMagnitude }
        guard start < end else { return nil }
        return try store.firstMessage(in: session, from: start, before: end, newestFirst: newestFirst, pageSize: pageSize, matching: match)
    }

    nonisolated static func pages(_ session: String, last count: Int, around place: Place?, keeping history: ConversationRoom? = nil,
                                  in store: ZoneStore, secret: Data, known: [String: Verified] = [:]) -> Pages {
        var pages = Pages(live: ConversationRoom())
        func room(_ things: ArraySlice<ZoneStore.MessageRow>, older: Bool, newer: Bool = false) -> ConversationRoom {
            var incomplete = false
            let pieces = things.compactMap { row -> ConversationPiece? in
                do {
                    var current: ConversationPiece
                    if let thing = row.changed {
                        guard let decoded = try pages.read(thing, secret: secret, known: known) else { return nil }
                        current = decoded
                    } else {
                        guard let cached = pages.pieces[row.name] ?? known[row.name] else { throw CocoaError(.fileReadCorruptFile) }
                        pages.pieces[row.name] = cached
                        guard let decoded = cached.piece else { return nil }
                        current = decoded
                    }
                    if var ask = current.record?.face?.answers, let source = ask.session {
                        let name = ZoneName.message(ask.message, in: source)
                        if let saved = try? store.displayThing(name), saved.session == source, saved.pen == .agent,
                           let original = try? pages.read(saved, secret: secret, known: known)?.record, original.role == "user", original.id == ask.message,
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
        do {
            let tail = try store.messages(in: session, count: count, known: known.values.map(\.stamp))
            let live = tail.suffix(count)
            let end = room(live, older: tail.count > count)
            pages.live = end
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
            let stamps = known.merging(pages.pieces) { _, fresh in fresh }.values.map(\.stamp)
            let before = try store.messages(in: session, at: anchor, count: place.before, known: stamps)
            let after = try store.messages(in: session, at: anchor, before: false, count: place.from, known: stamps)
            var page = Array(before.suffix(place.before))
            page += after.prefix(place.from)
            guard page.contains(where: { $0.name == place.name }) else { throw CocoaError(.fileReadUnknown) }
            let overlap = live.firstIndex { $0.name == page.last?.name }
            if let overlap { page += live[live.index(after: overlap)...] }
            let reading = room(page[...], older: before.count > place.before, newer: overlap == nil && after.count > place.from)
            pages.reading = reading
            pages.anchor = place
            return pages
        } catch {
            pages.live.readError = "I couldn’t read this conversation: \(error.localizedDescription)"
            return pages
        }
    }

    func index() -> Index { Self.index(in: store, secret: secret) }

    nonisolated static func index(in store: ZoneStore, secret: Data) -> Index {
        let kept = try? store.things(.conversation, forDisplay: true)
        let sessions = (kept ?? []).compactMap { thing -> ChatSession? in
            guard thing.pen == .agent, thing.isSealed(with: secret) else { return nil }
            return try? thing.read(ZoneConversation.self).session
        }.recentFirst(preferLastMessage: true)
        var index = Index(sessions: sessions)
        guard let thing = try? store.displayThing(ZoneName.order), thing.pen == .agent, thing.isSealed(with: secret),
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
            guard await UIApplication.shared.applicationState == .active else { throw CancellationError() }
            try Task.checkCancellation()
            try store.index(texts)
            page.next = batch.next
            await Task.yield()
        } while page.next != nil && page.hits.count < 30
        return page
    }

    func marked(_ id: String, of message: String, in session: String) -> ChatAttachmentSummary? {
        let name = ZoneName.message(message, in: session)
        guard let thing = try? store.displayThing(name), thing.session == session,
              let piece = ConversationPiece(thing, secret: secret),
              let row = piece.messages.first(where: { $0.id.uuidString == message }) else { return nil }
        let matches = row.attachments.filter { $0.id == id }
        return matches.count == 1 ? matches.first : nil
    }

    func file(_ attachment: String, of message: String, in session: String) -> ConversationFile? {
        let name = ZoneName.message(message, in: session)
        guard let thing = try? store.displayThing(name), thing.isSealed(with: secret),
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
            let answer = try? store.displayThing(ZoneName.message(ZoneName.answer(to: id).uuidString, in: session))?.read(ZoneMessage.self).times
            return ConversationTrip(id: id, pressed: pressed, saved: asked.times.saved, taken: asked.times.taken,
                                    firstWord: answer?.firstWord, finished: answer?.finished ?? asked.times.finished, drawn: drawn[ZoneName.answer(to: id).uuidString] ?? drawn[id])
        }
    }
}
