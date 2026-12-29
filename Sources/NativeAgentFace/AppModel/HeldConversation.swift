import Foundation
import NativeAgentShared
import Observation
// Blueprint: | `HeldConversation.swift` | `HeldConversation`: one conversation as this window holds it: the newest rows, and a stretch round each place asked for, each with their things and how many rows are missing before it, the lines above them, the row being written, whose last form stays, on disk too, until its saved one is here, and the user's place; where a message stands in the whole of it; it asks the body one question at a time, as it is opened, when the rows it kept are a stretch like any other and the newest page is asked for beside them, when the body says it changed, for more at either end of a stretch, for a place and for all of it, and when the last reader leaves keeps only the newest rows and those round the user's place |

@MainActor @Observable
final class HeldConversation {
    nonisolated static let page = 64
    private static let away = 6

    struct Fill: Hashable {
        var row: String
        var up: Bool
    }

    struct Kept: Codable, Equatable, Sendable {
        var conversation: String
        var rows: [HeldRow]
        var above: [TranscriptQuietLine]
        var older: Int
        var away: [HeldStretch]?
        var place: TranscriptPlace?
        var contactName: String?
        var unfinished: [HeldRow]?
    }

    private struct Need: Equatable {
        var changed = false
        var whole = false
        var fills: Set<Fill> = []
        var place: ConversationAsk.Place?
    }

    let session: String
    private(set) var stamp = 0
    private(set) var rowsStamp = 0
    @ObservationIgnored private(set) var stretches: [HeldStretch] = []
    @ObservationIgnored private(set) var rows: [HeldRow] = []
    @ObservationIgnored private(set) var indexed: TranscriptAttachmentData
    @ObservationIgnored private(set) var changedThings: (from: Int, ids: Set<String>)?
    @ObservationIgnored private var base: ConversationAnswer.Base?
    @ObservationIgnored private(set) var above: [TranscriptQuietLine] = []
    @ObservationIgnored private(set) var notice: ConversationFace?
    @ObservationIgnored private(set) var answered: ConversationRevision?
    @ObservationIgnored private(set) var issue: String?
    @ObservationIgnored private(set) var gone: ConversationAsk.Place?
    @ObservationIgnored private(set) var contactName: String?
    @ObservationIgnored private(set) var left = Date.distantPast
    @ObservationIgnored var place: TranscriptPlace?
    @ObservationIgnored private var ahead: TranscriptPlace?
    @ObservationIgnored private var ended: [HeldRow] = []
    @ObservationIgnored private var waitsForRows = false
    @ObservationIgnored private var unreadable = false
    @ObservationIgnored private var need = Need()
    @ObservationIgnored private var asked: Need?
    @ObservationIgnored private var askedAt: ConversationRevision?
    @ObservationIgnored private(set) var reading: Task<Void, Never>?
    @ObservationIgnored private var kept: Kept?
    @ObservationIgnored private var takes = 0
    @ObservationIgnored private var used: [String: Int] = [:]
    @ObservationIgnored private var readers: Set<UUID> = []
    @ObservationIgnored private var listening: Task<Void, Never>?
    @ObservationIgnored private weak var picture: HeldPicture?

    init(_ session: String, kept: Kept?, in picture: HeldPicture) {
        self.session = session
        indexed = TranscriptAttachmentData(sessionID: session)
        self.picture = picture
        if let kept, kept.conversation == session { restore(kept) }
    }

    func read(from files: HeldFiles) {
        reading = Task { [weak self, session] in
            let file = await files.reading(Kept.self, at: files.paths.conversation(session))
            guard let self else { return }
            reading = nil
            guard let file, file.conversation == session, let picture, picture.conversations[session] === self,
                  picture.hasPicture(session), !isHeld, notice?.writing == nil, rowsStamp == 0, place == nil else { return }
            restore(file)
            rowsStamp += 1
            stamp += 1
        }
    }

    private func restore(_ kept: Kept) {
        self.kept = kept
        stretches = (kept.away ?? []) + [HeldStretch(apart: kept.older, rows: kept.rows)]
        rows = stretches.flatMap(\.rows)
        indexed.add(rows)
        above = kept.above
        if contactName == nil { contactName = kept.contactName }
        (place, ahead, ended) = (kept.place, kept.place, kept.unfinished ?? [])
    }

    private func replyReading(in model: AppModel) -> ReplyReading? {
        _ = rowsStamp
        return model.face.slot(.sessionNavigation).select("reading." + session, as: SessionNavigationFace.self,
            { [session] in $0?.readings?[session] })
    }

    func waitingReply(in model: AppModel) -> HeldRow? {
        replyReading(in: model)?.waiting(in: rows, live: live?.id)
    }

    func readingPlace(in model: AppModel) -> ReplyReading.Place? {
        guard let reading = replyReading(in: model), let tail = stretches.last else { return nil }
        let gap = tail.rows.first { $0.record.face?.under?.contains { $0.id == TranscriptBlockID.gap } == true }
        return reading.place(in: tail.rows, live: live?.id, gapAfter: gap?.id)
    }

    static func readingsKnown(in model: AppModel) -> Bool {
        model.face.slot(.sessionNavigation).select("readings.known", as: SessionNavigationFace.self) { $0?.readings != nil }
    }

    var isHeld: Bool { !rows.isEmpty || !ended.isEmpty || answered != nil || live != nil }
    var isCurrent: Bool { asked == nil && answered != nil && Self.covers(answered, notice?.revision) }
    var isRead: Bool { !readers.isEmpty }
    var live: HeldRow? { waitsForRows ? nil : notice?.writing }
    var said: [HeldStretch] {
        guard !ended.isEmpty else { return stretches }
        let unsaved = unfinished
        guard let last = stretches.last else { return [HeldStretch(apart: 0, rows: unsaved)] }
        return stretches.dropLast() + [HeldStretch(apart: last.apart, rows: last.rows + unsaved)]
    }

    var unfinished: [HeldRow] { ended.filter { row in !rows.contains { $0.id == row.id } } }

    func holds(_ message: String) -> Bool { rows.contains { $0.id == message } || ended.contains { $0.id == message } || live?.id == message }
    func seeks(_ message: String) -> Bool { need.place == .message(message) || asked?.place == .message(message) }

    func rows(from place: Int) -> ArraySlice<HeldRow>? {
        var start = 0
        for stretch in stretches {
            start += stretch.apart
            guard place >= start else { return nil }
            if place < start + stretch.rows.count { return stretch.rows[(place - start)...] }
            start += stretch.rows.count
        }
        return stretches.last?.rows.suffix(1)
    }

    func place(of message: String) -> Int? {
        let id = ["gap-", "toolrun-"].reduce(message) { $0.hasPrefix($1) ? String($0.dropFirst($1.count)) : $0 }
        var start = 0
        for stretch in stretches {
            start += stretch.apart
            if let at = stretch.rows.firstIndex(where: { $0.id == id }) { return start + at }
            start += stretch.rows.count
        }
        return nil
    }

    func lines(from message: String, through last: String) -> Int {
        guard let first = rows.firstIndex(where: { $0.id == message }) else { return 0 }
        let end = rows[first...].firstIndex { $0.id == last } ?? first
        return rows[first...end].reduce(0) { lines, row in
            let words = row.content.utf8
            return lines + words.count / 80 + words.count(where: { $0 == 10 }) + 15 * row.things.count + 4
        } / 2
    }

    func thing(_ id: String) -> FaceResolvedAttachment? {
        _ = rowsStamp
        return indexed.things[id]
    }

    func takePlace() -> TranscriptPlace? {
        defer { ahead = nil }
        return ahead
    }

    func join(_ reader: UUID, seeking message: String? = nil) {
        guard let face = picture?.model?.face else { return }
        let first = readers.isEmpty
        guard readers.insert(reader).inserted else { return }
        if let message, !holds(message) { need.place = .message(message) }
        if first {
            answered = nil
            base = nil
            need.changed = true
            listen(to: face)
        }
        ask()
    }

    func leave(_ reader: UUID) {
        guard readers.remove(reader) != nil, readers.isEmpty else { return }
        listening?.cancel()
        listening = nil
        if let writing = live, !rows.contains(where: { $0.id == writing.id }) { finish(writing) }
        (need, notice, waitsForRows, left) = (Need(), nil, false, Date())
        trim()
        keep()
        picture?.makeRoom()
    }

    func fill(_ fills: Set<Fill>) {
        guard asked?.fills.isSuperset(of: fills) != true else { return }
        issue = nil
        need.fills.formUnion(fills)
        ask()
    }

    func reach(_ place: ConversationAsk.Place) {
        guard need.place != place, asked?.place != place else { return }
        issue = nil
        gone = nil
        need.place = place
        ask()
    }

    func reachAll() {
        guard asked?.whole != true else { return }
        issue = nil
        need.whole = true
        ask()
    }

    func askAgain() {
        base = nil
        issue = nil
        need.changed = true
        stamp += 1
        ask()
    }

    private func listen(to face: FaceFeed) {
        let selection = face.slot(.conversation(session: session)).selection("held", as: ConversationFace.self) { $0 }
        hear(selection.part)
        let changes = Observations { selection.part }
        listening = Task { [weak self] in
            for await next in changes {
                guard !Task.isCancelled, let self else { return }
                hear(next)
            }
        }
    }

    private func hear(_ next: ConversationFace?) {
        guard let next else { return }
        guard next != notice || unreadable else { return ask() }
        if let name = next.contactName { contactName = name }
        if case .unavailable(let failure) = next.state {
            (issue, unreadable) = (failure.localizedDescription, true)
            stamp += 1
            return
        }
        guard let revision = next.revision else { return }
        let before = notice?.writing
        notice = next
        if revision.life != base?.revision.life || unreadable { base = nil }
        if unreadable || revision != askedAt && !Self.covers(answered, revision) { need.changed = true }
        unreadable = false
        if let before, before.id != next.writing?.id {
            if !waitsForRows, !Self.covers(answered, revision) { finish(before) }
            waitsForRows = false
        }
        if !ended.isEmpty, Self.covers(answered, revision) {
            ended = []
            rowsStamp += 1
        }
        if let writing = next.writing, writing.id != before?.id, need.changed || asked != nil, !rows.contains(where: { $0.id == writing.id }) {
            waitsForRows = true
        }
        stamp += 1
        ask()
    }

    private func finish(_ row: HeldRow) {
        ended.removeAll { $0.id == row.id }
        ended.append(row)
        rowsStamp += 1
    }

    private static func covers(_ answered: ConversationRevision?, _ told: ConversationRevision?) -> Bool {
        guard let told else { return true }
        guard let answered else { return false }
        return answered.life == told.life && answered.count >= told.count
    }

    private func ask() {
        guard asked == nil, need != Need(), let model = picture?.model, model.conversationIsOpen(session) else { return }
        let held = switch need.place {
        case .message(let message)?: holds(message)
        case .row(let row)?: rows(from: row) != nil
        case nil: false
        }
        if held { (need.place, need.changed) = (nil, true) }
        let wanted = need, question = asking(wanted)
        need = Need()
        (asked, askedAt) = (wanted, notice?.revision)
        Task { [weak self, client = model.client] in
            let answer: Result<ConversationAnswer, any Error>
            do { answer = .success(try await Self.answer(to: question, from: client)) } catch { answer = .failure(error) }
            self?.settle(answer, connected: client.isConnected)
        }
    }

    private func asking(_ wanted: Need) -> ConversationAsk {
        let room = Self.away - (wanted.place == nil ? 0 : 1)
        let kept = Set(stretches.dropLast().compactMap(\.rows.first?.id).sorted { used[$0, default: 0] > used[$1, default: 0] }.prefix(room))
        let newest = stretches.count - 1
        let asked = stretches.enumerated().compactMap { index, stretch -> ConversationAsk.Stretch? in
            guard let first = stretch.rows.first?.id, let last = stretch.rows.last?.id, index == newest || kept.contains(first) else { return nil }
            func more(_ up: Bool) -> Int {
                wanted.fills.contains { fill in fill.up == up && stretch.rows.contains { $0.id == fill.row } } ? Self.page : 0
            }
            if index == newest, answered != nil || wanted.whole { return .init(from: first, through: nil, before: wanted.whole ? .max : more(true)) }
            return .init(from: first, through: last, before: more(true), after: more(false))
        }
        if let base, wanted.place == nil, !wanted.whole, wanted.fills.isEmpty, answered == base.revision {
            return ConversationAsk(session: session, stretches: asked, reaching: nil, holding: [:], base: base)
        }
        return ConversationAsk(session: session, stretches: asked, reaching: wanted.place, holding: Dictionary(
            rows.lazy.filter { !$0.digest.isEmpty }.map { ($0.id, $0.digest) }, uniquingKeysWith: { $1 }))
    }

    private static func answer(to question: ConversationAsk, from client: PipeFaceClient) async throws -> ConversationAnswer {
        switch try await client.act(.readConversation(question)) {
        case .conversation(let answer): return answer
        case .failed(let failure), .refused(let failure): throw failure
        default: throw FaceActReply.unexpectedTranscript
        }
    }

    private func settle(_ result: Result<ConversationAnswer, any Error>, connected: Bool) {
        guard let wanted = asked else { return }
        asked = nil
        waitsForRows = false
        stamp += 1
        do { try take(result.get(), for: wanted) } catch {
            base = nil
            if connected { issue = error.localizedDescription } else {
                need.changed = true
                need.whole = need.whole || wanted.whole
                need.fills.formUnion(wanted.fills)
                need.place = need.place ?? wanted.place
            }
            return
        }
        issue = nil
        ask()
    }

    private func take(_ answer: ConversationAnswer, for wanted: Need) throws {
        guard answer.session == session else { throw FaceActReply.unexpectedTranscript }
        let settled = !ended.isEmpty && notice.map { Self.covers(answer.revision, $0.revision) } == true
        let changed: Bool
        if let edits = answer.changes {
            guard edits.from == base else {
                base = nil
                need.changed = true
                return
            }
            changed = try apply(edits, answer)
        } else {
            changed = try reconcile(answer, for: wanted)
        }
        if let place = wanted.place { gone = answer.missing ? place : nil }
        answered = answer.revision
        base = answer.base
        if Self.covers(answered, notice?.revision) { need.changed = false }
        guard changed || settled else { return }
        if settled { ended = [] }
        rowsStamp += 1
        keep()
    }

    private func reconcile(_ answer: ConversationAnswer, for wanted: Need) throws -> Bool {
        let known = Dictionary([rows, answer.rows].joined().lazy.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        var used: [String: Int] = [:]
        let filled = Set(wanted.fills.map(\.row))
        takes += 1
        let next = try answer.stretches.map { stretch in
            let rows = try stretch.order.map { id in
                guard let row = known[id] else { throw FaceActReply.unexpectedTranscript }
                return row
            }
            if let first = rows.first?.id {
                used[first] = rows.contains { filled.contains($0.id) } ? takes : rows.lazy.compactMap { self.used[$0.id] }.max() ?? takes
            }
            return HeldStretch(apart: stretch.apart, rows: rows)
        }
        self.used = used
        guard next != stretches || answer.above != above else { return false }
        (stretches, above) = (next, answer.above)
        reindex()
        return true
    }

    private func reindex() {
        rows = stretches.flatMap(\.rows)
        indexed = TranscriptAttachmentData(sessionID: session)
        indexed.add(rows)
        changedThings = nil
    }

    private func apply(_ edits: ConversationAnswer.Changes, _ answer: ConversationAnswer) throws -> Bool {
        let moved = !edits.removed.isEmpty || !edits.inserted.isEmpty || edits.spans != nil
        guard moved || !edits.replaced.isEmpty || edits.aboveChanged else { return false }
        let removed: [HeldRow]
        if moved {
            removed = try splice(edits, answer.rows)
        } else {
            removed = try replace(edits.replaced, with: answer.rows[...], in: &rows)
            for (index, row) in zip(edits.replaced, answer.rows) {
                var offset = index
                for part in stretches.indices {
                    if offset < stretches[part].rows.count {
                        stretches[part].rows[offset] = row
                        break
                    }
                    offset -= stretches[part].rows.count
                }
            }
        }
        if edits.aboveChanged { above = answer.above }
        changedThings = (rowsStamp, indexed.replace(removed, with: answer.rows, among: rows))
        return true
    }

    private func replace(_ indices: [Int], with added: ArraySlice<HeldRow>, in rows: inout [HeldRow]) throws -> [HeldRow] {
        guard added.count == indices.count else { throw FaceActReply.unexpectedTranscript }
        for (index, row) in zip(indices, added) {
            guard rows.indices.contains(index), rows[index].id == row.id else { throw FaceActReply.unexpectedTranscript }
        }
        let removed = indices.map { rows[$0] }
        for (index, row) in zip(indices, added) { rows[index] = row }
        return removed
    }

    private func splice(_ edits: ConversationAnswer.Changes, _ changed: [HeldRow]) throws -> [HeldRow] {
        var next = rows, removed: [HeldRow] = [], added = changed[...]
        for range in edits.removed.reversed() {
            guard range.lowerBound >= 0, range.upperBound <= next.count else { throw FaceActReply.unexpectedTranscript }
            removed += next[range]
            next.removeSubrange(range)
        }
        for range in edits.inserted {
            guard range.lowerBound >= 0, range.lowerBound <= next.count, range.count <= added.count else { throw FaceActReply.unexpectedTranscript }
            next.insert(contentsOf: added.prefix(range.count), at: range.lowerBound)
            added = added.dropFirst(range.count)
        }
        removed += try replace(edits.replaced, with: added, in: &next)
        let layout = edits.spans?.map { ($0.apart, $0.count) } ?? stretches.map { ($0.apart, $0.rows.count) }
        var rest = next[...], recent: [String: Int] = [:]
        let parts = try layout.map { apart, count in
            guard count >= 0, count <= rest.count else { throw FaceActReply.unexpectedTranscript }
            let part = rest.prefix(count)
            if let first = part.first {
                recent[first.id] = used[first.id] ?? part.lazy.compactMap { self.used[$0.id] }.max() ?? takes
            }
            rest = rest.dropFirst(count)
            return HeldStretch(apart: apart, rows: Array(part))
        }
        guard rest.isEmpty else { throw FaceActReply.unexpectedTranscript }
        (used, stretches, rows) = (recent, parts, next)
        return removed
    }

    private func resting() -> [HeldStretch] {
        var resting: [HeldStretch] = [], missing = 0
        for (index, stretch) in stretches.enumerated() {
            let rows = stretch.rows, runs = { (range: Range<Int>) in TranscriptGrouping.runs(range, of: rows.count) { TranscriptGrouping.inRun(rows[$0]) } }
            var kept: [Range<Int>] = []
            if let stands = place.flatMap({ place in rows.firstIndex { $0.id == place.openingMessageID } ?? rows.firstIndex { $0.id == place.message } }) {
                kept.append(runs(max(0, stands - Self.page)..<min(rows.count, stands + Self.page + 1)))
            }
            if index == stretches.count - 1 {
                let newest = runs((rows.count > 2 * Self.page ? rows.count - Self.page : 0)..<rows.count)
                if let last = kept.last, last.upperBound >= newest.lowerBound { kept = [min(last.lowerBound, newest.lowerBound)..<rows.count] }
                else { kept.append(newest) }
            }
            var end = 0
            missing += stretch.apart
            for range in kept {
                resting.append(HeldStretch(apart: missing + range.lowerBound - end, rows: Array(rows[range])))
                (missing, end) = (0, range.upperBound)
            }
            missing += rows.count - end
        }
        return resting
    }

    private func trim() {
        guard asked == nil else { return }
        let next = resting()
        guard next != stretches else { return }
        if next.first?.rows.first?.id != rows.first?.id { above = [] }
        stretches = next
        base = nil
        reindex()
        rowsStamp += 1
    }

    func keep() {
        guard let picture else { return }
        let unfinished = (ended.filter { $0.id != live?.id } + [live].compactMap { $0 }).filter { row in !rows.contains { $0.id == row.id } }
        guard !rows.isEmpty || !unfinished.isEmpty else {
            if answered != nil, kept != nil {
                kept = nil
                picture.keep(nil, of: session)
            }
            return
        }
        let resting = self.resting().map { HeldStretch(apart: $0.apart, rows: $0.rows.map(bare)) }, newest = resting.last
        let next = Kept(conversation: session, rows: newest?.rows ?? [], above: resting.first?.rows.first?.id == rows.first?.id ? above : [],
                        older: newest?.apart ?? 0, away: resting.count > 1 ? Array(resting.dropLast()) : nil, place: place, contactName: contactName,
                        unfinished: unfinished.isEmpty ? nil : unfinished.map(bare))
        guard next != kept else { return }
        kept = next
        picture.keep(next, of: session)
    }

    private func bare(_ row: HeldRow) -> HeldRow {
        let quotesElsewhere = row.record.face?.answers?.session.map { $0 != session } == true
        guard quotesElsewhere || row.things.contains(where: { $0.secureCard != nil }) else { return row }
        var bare = row
        if quotesElsewhere { bare.record.face?.answers = nil }
        for index in bare.things.indices { bare.things[index].secureCard = nil }
        bare.digest = ""
        return bare
    }
}
