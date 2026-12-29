import Darwin
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ClaudeSessions+Story.swift` | Read a Claude Code transcript from its end as exchanges, passing over the rows that say nothing about them, or only how its newest turn ended |

extension ClaudeSessions.Sources {
    private static let storyRow = 16 * 1024 * 1024

    struct Tail: Sendable {
        var at: String?
        var cwd: String?
        var title: String?
        var model: String?
        var asked: String?
        var askedAt: String?
        var latest: String?
        var exchange = Presence.Exchange()
        var closing: String?
        var why: String?
        var ended: SessionStory.Ending?
        var request: String?

        fileprivate mutating func finish(_ story: SessionStory.Exchange, row: Fields?, peer: PeerOpener? = nil, draft: Draft) {
            latest = story.latest
            ended = story.ended
            closing = Presence.kept((story.answer ?? story.lastSaid)?.text)
            why = Presence.kept(story.why?.text, 300)
            exchange = draft.turn
            exchange.endedAt = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(draft.endedAt)
            exchange.question = Presence.kept(story.question?.text)
            if story.ended == .answered { exchange.lastWords(story.answer?.text) }
            guard let row else { return }
            exchange.id = SessionStory.identifier(row["uuid"])
            exchange.after = SessionStory.identifier(row["parentUuid"])
            exchange.askedAt = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(row["timestamp"]?.nonblankString)
            exchange.by = story.by
            if let peer {
                exchange.client = peer.message
                exchange.sender = SessionStory.identifier(peer.origin["fromSession"])
                if let relay = peer.relay {
                    exchange.relay = relay
                    exchange.digest = peer.body.map { SHA256Hex.of(utf8: $0) }
                } else {
                    exchange.incoming = exchange.client
                    request = Presence.kept(peer.body)
                }
            } else if let text = ClaudeSessions.Sources.words(row["message"]?.objectValue?["content"]) {
                exchange.digest = SHA256Hex.of(utf8: text)
            }
            if let asked = story.asked, !asked.isEmpty { request = Presence.kept(asked.line.text) }
        }
    }

    struct Briefs: Sendable, Equatable {
        fileprivate let digests: Set<String>

        fileprivate func sent(_ content: JSONValue?) -> Bool {
            guard !digests.isEmpty, let text = ClaudeSessions.Sources.words(content) else { return false }
            return digests.contains(SHA256Hex.of(utf8: text)) || digests.contains(SHA256Hex.of(utf8: JobAttempt.resuming(text)))
        }
    }

    func briefs(_ id: String, in jobs: [AgentJob]) -> Briefs {
        Briefs(digests: Set(jobs.compactMap { $0.send == nil && ($0.session == id || $0.attempt?.id == id) ? $0.attempt?.digest : nil }))
    }

    fileprivate enum Heard {
        case asked(SessionWords, by: String?)
        case added(SessionWords)
        case notice(String)
        case woken(String)
        case interrupted
        case results([String])
        case said(Fields)
        case nothing

        var asks: Bool {
            switch self {
            case .asked, .added, .woken: true
            default: false
            }
        }

        var compacts: Bool { if case .notice(SessionWords.compaction) = self { true } else { false } }

        func settles(_ row: Fields) -> Bool {
            switch self {
            case .interrupted: true
            case .said(let message):
                row["isApiErrorMessage"] == .bool(true) || message["model"] == .string("<synthetic>")
                    || ["end_turn", "stop_sequence"].contains(message["stop_reason"]?.stringValue)
            default: false
            }
        }
    }

    private enum Glance {
        case parse
        case result(String)
        case pass
    }

    private static func heard(_ row: Fields, briefs: Briefs, relay: Bool) -> Heard {
        if relay { return .asked(SessionWords(), by: SessionStory.throughNativeAgent) }
        guard row["isSidechain"] != .bool(true) else { return .nothing }
        switch row["type"]?.stringValue {
        case "assistant":
            return row["message"]?.objectValue.map(Heard.said) ?? .nothing
        case "attachment":
            if ClaudeSessions.TaskNotice(row) != nil { return .woken(SessionWords.task) }
            guard let queued = row["attachment"]?.objectValue, queued["type"] == .string("queued_command") else { return .nothing }
            if let told = notice(queued["origin"]?.objectValue, mode: queued["commandMode"]?.stringValue) { return .notice(told) }
            let words = SessionWords(content: queued["prompt"])
            return words.isEmpty ? words.notice.map(Heard.notice) ?? .nothing : .added(words)
        case "user":
            let content = row["message"]?.objectValue?["content"]
            let results = JSONValue.objectArray(content).filter { $0["type"] == .string("tool_result") }
            if !results.isEmpty { return .results(results.compactMap { $0["tool_use_id"]?.stringValue }) }
            if row["isCompactSummary"] == .bool(true) { return .notice(SessionWords.compaction) }
            let origin = row["origin"]?.objectValue
            let words = SessionWords(content: content)
            if words.notices.contains(SessionWords.schedule), words.text.isEmpty || origin?["kind"] == .string("task-notification") {
                return .asked(SessionWords(), by: SessionWords.schedule)
            }
            if ClaudeSessions.TaskNotice(row) != nil { return .woken(SessionWords.task) }
            if let told = notice(origin, mode: nil) { return .woken(told) }
            if row["isMeta"] == .bool(true) { return .nothing }
            if ClaudeSessions.interruption(content) { return .interrupted }
            if words.isEmpty { return words.notice.map(Heard.woken) ?? .nothing }
            return briefs.sent(content) ? .asked(SessionWords(), by: SessionStory.throughNativeAgent) : .asked(words, by: nil)
        default: return .nothing
        }
    }

    private static func notice(_ origin: Fields?, mode: String?) -> String? {
        switch origin?["kind"]?.stringValue ?? mode {
        case "peer"?: SessionWords.peer
        case "task-notification"?: SessionWords.task
        default: nil
        }
    }

    static func holds(_ needle: [UInt8], in bytes: Data, within: Int = .max) -> Int? {
        let span = bytes.span
        let last = min(span.count, within) - needle.count
        guard last >= 0 else { return nil }
        let first = needle[0]
        for index in 0...last where span[index] == first {
            var at = 1
            while at < needle.count, span[index + at] == needle[at] { at += 1 }
            if at == needle.count { return index + at }
        }
        return nil
    }

    private static let typed = Array(#"{"type":""#.utf8)
    private static let kept = ["user", "assistant", "attachment", "system", "custom-title", "ai-title"].map { Array((#"{"type":""# + $0 + "\"").utf8) }
    private static let resultMark = Array(#""tool_use_id":""#.utf8)
    private static let sidechain = Array(#""isSidechain":true"#.utf8)
    private static let saidMark = Array(#""role":"assistant""#.utf8)
    private static let attachment = Array(#""attachment":{"#.utf8)
    private static let queued = Array(#""queued_command""#.utf8)
    private static let sent = Array(#""SendMessage""#.utf8)
    private static let changes = [#""msg_id":"#, #""gitOperation":"#, #""bashEditDiff":"#, #""structuredPatch":"#].map { Array($0.utf8) }

    private static func glance(_ row: Data, sealed: Bool, changed: Bool) -> Glance {
        if holds(typed, in: row, within: typed.count) != nil {
            return kept.contains { holds($0, in: row, within: $0.count) != nil } ? .parse : .pass
        }
        if holds(sidechain, in: row, within: headBytes) != nil { return .pass }
        if let start = holds(resultMark, in: row, within: headBytes) {
            if changed, Self.changes.contains(where: { holds($0, in: row) != nil }) { return .parse }
            return .result(String(decoding: row[start..<min(start + 128, row.count)].prefix { $0 != 34 }, as: UTF8.self))
        }
        if holds(attachment, in: row, within: headBytes) != nil { return holds(queued, in: row, within: headBytes) == nil ? .pass : .parse }
        if changed && sealed && holds(sent, in: row) != nil { return .parse }
        return sealed && holds(saidMark, in: row, within: headBytes) != nil ? .pass : .parse
    }

    func tail(_ file: FileHandle, size: UInt64, saved: Saved?, briefs: Briefs, standing: SessionStory.Standing? = nil, floor: UInt64? = nil, newestOnly: Bool = false) throws -> Tail {
        var tail = Tail(title: saved?.title, model: saved?.model)
        var draft = Draft(folder: saved?.cwd, detailed: true)
        var started = false
        var walk = Walk(from: size)
        if floor == size { return tail }
        _ = try Self.rows(file, before: size, budget: Self.span(size, from: floor), limit: Self.storyRow) { piece, offset in
            if let floor, offset < floor { return false }
            guard walk.goes(piece, to: offset, within: 32 * 1024 * 1024) else { return false }
            let detailing = standing != nil && !started
            let sealed = tail.model != nil && tail.at != nil && (!detailing || draft.sealed)
            guard case .whole(let bytes) = piece else { return true }
            switch Self.glance(bytes, sealed: sealed, changed: detailing) {
            case .pass: return true
            case .result(let id):
                if detailing { draft.result(id) }
                return true
            case .parse: break
            }
            guard let row = try? JSONValue.parse(bytes).objectValue else { return true }
            if tail.title == nil { tail.title = (row["customTitle"] ?? row["aiTitle"])?.nonblankString }
            if tail.at == nil { tail.at = row["timestamp"]?.nonblankString }
            if tail.cwd == nil { tail.cwd = row["cwd"]?.nonblankString }
            let peer = PeerOpener(row)
            let heard = Self.heard(row, briefs: briefs, relay: peer?.relay != nil)
            if detailing {
                let opener: (SessionWords?, String?)?
                switch heard {
                case .asked(let words, let by): opener = (words, by)
                case .woken(SessionWords.task), .notice(SessionWords.task): opener = (nil, SessionWords.task)
                case .woken(SessionWords.peer): opener = (nil, SessionWords.peer)
                case .notice(SessionWords.peer) where peer != nil: opener = (nil, SessionWords.peer)
                default: opener = nil
                }
                if let opener {
                    started = true
                    let story = draft.close(asked: opener.0, by: opener.1, at: row["timestamp"]?.nonblankString, standing: standing)
                    tail.finish(story, row: row, peer: peer, draft: draft)
                } else { draft.hear(heard, row: row) }
            }
            switch heard {
            case .asked(let words, by: nil), .added(let words):
                if tail.asked == nil, !words.command {
                    tail.asked = SessionStory.clip(words.line, 300).text
                    tail.askedAt = row["timestamp"]?.nonblankString
                }
            case .said(let message):
                if tail.model == nil, message["model"] != .string("<synthetic>") { tail.model = message["model"]?.nonblankString }
            default: break
            }
            if newestOnly && started { return false }
            return tail.at == nil || tail.title == nil || tail.model == nil || (standing != nil && (!started || tail.asked == nil))
        }
        if let standing, !started, !draft.isEmpty {
            let story = draft.close(asked: nil, by: nil, at: nil, standing: standing)
            tail.finish(story, row: nil, draft: draft)
        }
        return tail
    }

    private static func span(_ end: UInt64, from floor: UInt64?) -> UInt64 {
        guard let floor, floor > 0 else { return end }
        return end - min(end, floor - 1)
    }

    private struct Walk {
        private(set) var reached: UInt64
        private var weight: UInt64 = 0
        private var began = false

        init(from offset: UInt64) { reached = offset }

        mutating func goes(_ row: Row, to offset: UInt64, within budget: UInt64) -> Bool {
            if began, weight >= budget { return false }
            if case .whole = row { weight += reached - offset }
            began = true
            reached = offset
            return true
        }
    }

    fileprivate struct Draft {
        var exchange = SessionStory.Exchange()
        let folder: String?
        let detailed: Bool
        let remarks: Bool
        private var settled = false
        private(set) var spoke = false
        private var closing: String?
        private var texts: [String] = []
        private var added = false
        private(set) var sealed = false
        private var results = Set<String>()
        private(set) var endedAt: String?
        private(set) var turn = Presence.Exchange()
        private var deliveries: [String: String] = [:]
        private var oldest: String?

        init(folder: String?, detailed: Bool, remarks: Bool = false) {
            self.remarks = remarks
            self.folder = folder
            self.detailed = detailed
        }

        var isEmpty: Bool { !spoke && !added }

        var hasNews: Bool { exchange.changed.told != nil || exchange.ended == .stopped || !exchange.notices.isEmpty }

        private mutating func settle(_ ending: SessionStory.Ending, at: String? = nil) {
            guard !settled else { return }
            settled = true
            exchange.ended = ending
            endedAt = at
        }

        mutating func result(_ id: String) {
            settle(.unrecorded)
            if exchange.ended == .unrecorded { results.insert(id) }
        }

        mutating func hear(_ heard: Heard, row: Fields, before: String? = nil) {
            let at = row["timestamp"]?.nonblankString
            if let at { oldest = at }
            if detailed {
                exchange.changed.claude(row, folder: folder)
                if let result = row["toolUseResult"]?.objectValue, let message = SessionStory.identifier(result["msg_id"]),
                   result["success"] == .bool(true), case .results(let tools) = heard, tools.count == 1 {
                    deliveries[tools[0]] = message
                }
                if case .said(let message) = heard, row["isApiErrorMessage"] != .bool(true), message["model"] != .string("<synthetic>") {
                    if turn.reply == nil { turn.reply = SessionStory.identifier(row["uuid"]) }
                    for block in JSONValue.objectArray(message["content"]) where block["name"] == .string("SendMessage") {
                        guard let key = block["id"]?.nonblankString, let input = block["input"]?.objectValue,
                              let target = (input["to"] ?? input["recipient"])?.nonblankString else { continue }
                        turn.sent[deliveries[key] ?? key] = target
                    }
                }
            }
            switch heard {
            case .results(let ids): for id in ids { result(id) }
            case .interrupted: settle(.stopped, at: at)
            case .added(let words):
                settle(.unrecorded)
                added = true
                exchange.trail.asked(words, at: at, before: before)
            case .notice(let label), .woken(let label): exchange.notices[label, default: 0] += 1
            case .said(let message): say(message, row: row, at: at, before: before)
            case .asked, .nothing: break
            }
        }

        private mutating func say(_ message: Fields, row: Fields, at: String?, before: String?) {
            if row["isApiErrorMessage"] == .bool(true) {
                spoke = true
                if !settled { exchange.why = row["error"]?.nonblankString.map(Told.init) }
                settle(.failed, at: at)
                return
            }
            guard message["model"] != .string("<synthetic>") else { return }
            spoke = true
            let id = message["id"]?.nonblankString ?? row["uuid"]?.nonblankString ?? ""
            func trimmed(_ words: String?) -> String? {
                words.flatMap { $0.contains { !$0.isWhitespace } ? $0.trimmingCharacters(in: .whitespacesAndNewlines) : nil }
            }
            func remark(_ words: String) {
                if texts.isEmpty, exchange.lastSaid == nil { exchange.lastSaid = Told(words) }
                else if remarks { exchange.trail.said(words, at: at, before: before) }
            }
            let words = trimmed(ClaudeSessions.Sources.words(message["content"]))
            let narrated = trimmed(ClaudeSessions.Sources.narrated(message["content"]))
            if closing == nil, ["end_turn", "stop_sequence"].contains(message["stop_reason"]?.stringValue) {
                closing = id
                settle(.answered, at: at)
            }
            if let closing {
                if let words { if closing == id { texts.append(words) } else { remark(words) } }
                if let narrated { remark(narrated) }
                if closing != id { sealed = !texts.isEmpty || exchange.lastSaid != nil }
                return
            }
            settle(.unrecorded)
            if let words { remark(words) }
            if let narrated { remark(narrated) }
            guard exchange.ended == .unrecorded, exchange.question == nil else { return }
            for block in JSONValue.objectArray(message["content"]) where block["type"] == .string("tool_use") {
                guard let tool = block["id"]?.stringValue, !results.contains(tool) else { continue }
                switch block["name"]?.stringValue {
                case "AskUserQuestion"?:
                    exchange.ended = .waiting
                    exchange.question = Told(JSONValue.objectArray(block["input"]?.objectValue?["questions"])
                        .compactMap { $0["question"]?.nonblankString }.joined(separator: "\n"))
                case "ExitPlanMode"?:
                    exchange.ended = .waiting
                    exchange.question = Told("Approve its plan?")
                default: continue
                }
            }
        }

        mutating func close(asked: SessionWords?, by: String?, at: String?, standing: SessionStory.Standing?) -> SessionStory.Exchange {
            exchange.asked = asked
            exchange.by = by
            exchange.at = at ?? oldest
            exchange.answer = texts.isEmpty ? nil : Told(texts.reversed().joined(separator: "\n\n"))
            if exchange.answer != nil { exchange.lastSaid = nil }
            if standing == .working, exchange.ended == .unrecorded {
                exchange.ended = .going
            } else if standing == .waiting, exchange.ended == .unrecorded {
                exchange.ended = .waiting
            }
            if [.answered, .stopped, .failed].contains(exchange.ended) {
                exchange.seconds = SessionStory.since(exchange.at, endedAt)
                exchange.endedAt = endedAt
            }
            return exchange
        }
    }

    private struct Cursor {
        let offset: UInt64
        let opens: Bool

        func text(_ id: String) -> String { "\(id):\(offset)" + (opens ? ":ask" : "") }

        init(_ offset: UInt64, opens: Bool) {
            self.offset = offset
            self.opens = opens
        }

        init(_ value: JSONValue, session id: String, file: FileHandle, size: UInt64) throws {
            let parts = value.stringValue?.split(separator: ":", omittingEmptySubsequences: false) ?? []
            guard parts.count == 2 || (parts.count == 3 && parts[2] == "ask"), parts[0] == id, let offset = UInt64(parts[1]),
                  offset > 0, offset < size else { throw JobRefusal("Use next_cursor from a read of this Claude Code session.") }
            try file.seek(toOffset: offset - 1)
            guard try file.read(upToCount: 1) == Data([10]) else {
                throw JobRefusal("Use next_cursor from a read of this Claude Code session.")
            }
            self.init(offset, opens: parts.count == 3)
        }
    }

    private static func boundary(_ file: FileHandle, size: UInt64, session: String, since: JSONValue?) throws
        -> (floor: UInt64?, through: String?) {
        var info = stat()
        guard unsafe fstat(file.fileDescriptor, &info) == 0 else { throw JobDoorFailure("I couldn’t identify the transcript.") }
        let identity = "\(info.st_dev):\(info.st_ino)"
        func check(_ end: UInt64) throws -> String? {
            guard end <= size else { return nil }
            let count = Int(min(end, 4096))
            try file.seek(toOffset: end - UInt64(count))
            var bytes = Data("\(identity):\(session):\(end):".utf8)
            if count > 0 {
                guard let tail = try file.read(upToCount: count), tail.count == count, tail.last == 10 else { return nil }
                bytes.append(tail)
            }
            return String(SHA256Hex.of(bytes).prefix(24))
        }
        var floor: UInt64?
        if let since {
            let mark = try SessionStory.Position(since, session: session)
            guard let at = UInt64(mark.anchor), try check(at) == mark.check else {
                throw JobRefusal("I can’t match that point in the transcript. Read the session without since.")
            }
            floor = at
        }
        let through = try check(size).map { SessionStory.Position.text(session: session, anchor: String(size), check: $0) }
        return (floor, through)
    }

    @concurrent func read(_ id: String, input: Fields, local: ClaudeSessions.Local, reading: SessionStory.Reading? = nil, jobs held: [AgentJob]? = nil, beside: Int = 0) async throws
        -> (session: ClaudeSession, whole: Bool) {
        let room = SessionStory.room(turn, beside: beside), limit = try SessionStory.limit(input, room)
        let file = try open(local.transcripts[id] ?? transcript(id))
        defer { try? file.close() }
        let size = try file.seekToEnd()
        let start = try input["cursor"].map { try Cursor($0, session: id, file: file, size: size) }
        let (since, from) = try SessionStory.Position.since(input["since"], session: id)
        if input["since"] != nil && input["after"] != nil { throw JobRefusal("Use since for news or after for a sent message.") }
        var mark: (floor: UInt64?, through: String?) = (nil, nil)
        if since != nil || (start == nil && input["after"] == nil) {
            mark = try Self.boundary(file, size: size, session: id, since: since)
        }
        if let start, let floor = mark.floor, start.offset <= floor { throw JobRefusal("That page precedes since.") }
        let evidence = try input["after"].map { try self.evidence(file, size: size, session: id, after: $0) }
        let live = local.live[id]
        let standing = local.standing(id)
        let jobs = held ?? (try? AgentJobStore(dataRoot: root).jobs())
        let briefs = self.briefs(id, in: jobs ?? [])
        let index = local.catalog
        let saved = index.sessions[id]
        let last = try tail(file, size: size, saved: saved, briefs: briefs, floor: mark.floor)
        var about = head(saved: saved, tail: last, name: live?.name, cwd: live?.cwd, startedAt: live?.startedAt, standing: standing)
        if since == nil, about.began == nil { about.began = try? Self.began(file) }

        var previous = reading?.previous
        if since == nil, let ask = previous {
            do { _ = try Self.boundary(file, size: size, session: id, since: .string(ask.through)) }
            catch is JobRefusal { previous = nil }
        }
        var page = SessionStory.Page(room: room, limit: limit, updates: since != nil, previous: previous, from: from)
        var next: Cursor?
        var skipped = 0, unavailable = 0
        if evidence?.found != false, mark.floor != size {
            let assigned = (jobs ?? []).filter {
                $0.destination != nil && $0.send?.session == id && turn.verifiedSessionID != nil && $0.commission.session == turn.verifiedSessionID
            }
            (next, skipped) = try exchanges(file, before: start?.offset ?? size, opening: start, session: id, floor: mark.floor ?? evidence?.anchor,
                                            folder: about.folder, standing: standing, briefs: briefs, assigned: assigned, unavailable: &unavailable, page: &page)
            if page.past { next = nil }
        }
        skipped = max(skipped, evidence?.skipped ?? 0)
        var entry = ClaudeSession(id, about)
        if start == nil, evidence == nil, skipped == 0 {
            entry.through = mark.through
            if mark.through == nil { entry.detail = "The last transcript row is unfinished." }
        }
        if saved?.archived == true { entry.archived = true }
        Self.waits(live: live, saved: saved, presence: local.presences[id], into: &entry)
        (entry.exchanges, entry.clipped, entry.nextCursor) = (page.rows, page.clipped, next?.text(id))
        if skipped > 0 { entry.skippedRows = skipped }
        if skipped == 0, mark.through != nil { entry.earlierAsk = page.earlierAsk }
        if let prior = reading?.previous, entry.earlierAsk == nil, mark.floor != size,
           previous == nil || page.head?.id != prior.id || page.head?.offset != prior.offset || skipped > 0 {
            entry.detail = [entry.detail, "I couldn’t verify the earlier ask."].compactMap { $0 }.joined(separator: " ")
        }
        if entry.detail == nil || since == nil { reading?.reached(page, through: entry.through) }
        if live == nil, local.unreadRecords > 0 {
            entry.standingUnavailable = "\(local.unreadRecords) of Claude Code's running-session records could not be read."
        }
        if jobs == nil { entry.jobsUnavailable = true }
        if saved == nil, index.unavailable > 0 { entry.unavailableIndexFolders = index.unavailable }
        evidence?.tell(&entry)
        if let after = input["after"]?.nonblankString, let scope = turn.verifiedSessionID {
            let sends = (jobs ?? []).filter { $0.matchesClaudeSend(id, after: after, scope: scope) }
            if sends.count == 1, let saved = sends.first {
                let current = await observedSend(saved)
                entry.messageFacts = current.messageFacts
                entry.answered = current.messageStanding?.answer == .came ? true : nil
            } else if sends.count > 1 || jobs == nil {
                entry.answered = nil
            }
        }
        if unavailable > 0 { entry.unavailableRelayEvidence = (entry.unavailableRelayEvidence ?? 0) + unavailable }
        return (entry, skipped == 0 && unavailable == 0 && evidence?.complete != false)
    }

    private static func began(_ file: FileHandle) throws -> String? {
        try file.seek(toOffset: 0)
        guard let bytes = try file.read(upToCount: 256 * 1024) else { return nil }
        return bytes.split(separator: 10).lazy.compactMap { try? JSONValue.parse(Data($0)).objectValue?["timestamp"]?.nonblankString }.first
    }

    private struct Opener {
        let id: String?
        let label: String
        let at: String?
        let offset: UInt64
    }

    private func exchanges(_ file: FileHandle, before: UInt64, opening: Cursor?, session id: String, floor: UInt64?, folder: String?,
                           standing: SessionStory.Standing, briefs: Briefs, assigned: [AgentJob],
                           unavailable: inout Int, page: inout SessionStory.Page) throws -> (Cursor?, Int) {
        var skipped = 0
        var edge = opening
        var full = false
        var resume: Cursor?
        var unchanged = false
        var unfinished = opening == nil
        var opener: Opener?
        var draft = Draft(folder: folder, detailed: true, remarks: page.hears)
        var walk = Walk(from: before)

        func finish(_ asked: SessionWords?, by: String?, at: String?, earlier: Bool = false, ask: String? = nil, offset: UInt64? = nil) -> Bool {
            let newest = page.rows.isEmpty && edge == nil
            var exchange = draft.close(asked: asked, by: by, at: at, standing: newest ? standing : nil)
            exchange.beganEarlier = earlier
            exchange.cursor = edge?.text(id)
            if let opening, !opening.opens, page.rows.isEmpty {
                exchange.ended = .later
                exchange.seconds = nil
            }
            return page.take(exchange, id: ask, offset: offset, unchanged: full || (unchanged && page.previous?.id == ask))
        }

        func close(_ asked: SessionWords?, by: String?, at: String?, offset: UInt64, ask: String?) -> Bool {
            let waits = edge == nil && standing == .working
            let answersNothing = asked?.command != false && draft.isEmpty && !waits
            let taken = answersNothing || finish(asked, by: by, at: at, ask: ask, offset: offset)
            if !full, !taken || page.full {
                full = true
                resume = taken ? Cursor(offset, opens: true) : edge
            }
            edge = Cursor(offset, opens: true)
            unchanged = false
            draft = Draft(folder: folder, detailed: !full && page.opensWhole, remarks: page.seeking || (!full && page.hears))
            if full { return page.seeking && offset > (page.previous?.offset ?? 0) }
            return true
        }

        func waken(settled: Bool, compacted: Bool) -> Bool {
            guard let woke = opener, !compacted else { return true }
            opener = nil
            if settled { return close(nil, by: woke.label, at: woke.at, offset: woke.offset, ask: woke.id) }
            draft.hear(.notice(woke.label), row: [:])
            return true
        }

        let lower = page.updates ? page.previous?.offset ?? floor : floor
        let span = page.updates ? Self.span(before, from: lower) : before
        let scanned = try Self.rows(file, before: before, budget: span, limit: Self.storyRow) { piece, offset in
            defer { unfinished = false }
            if let lower, offset < lower { return false }
            if page.updates, let floor, walk.reached >= floor, offset < floor {
                unchanged = draft.isEmpty && !draft.hasNews && opener == nil
            }
            guard walk.goes(piece, to: offset, within: UInt64(page.rows.isEmpty ? 256 : 48) * 1024 * 1024) else { return false }
            let bytes: Data
            let entire: Bool
            switch piece {
            case .whole(let held): (bytes, entire) = (held, true)
            case .head(let held): (bytes, entire) = (held, false)
            }
            switch Self.glance(bytes, sealed: draft.sealed && !draft.remarks && opener == nil, changed: entire && draft.detailed) {
            case .pass: return true
            case .result(let tool):
                guard waken(settled: false, compacted: false) else { return false }
                draft.result(tool)
                return true
            case .parse: break
            }
            guard entire, let row = try? JSONValue.parse(bytes).objectValue else {
                if !entire || !unfinished { skipped += 1 }
                return true
            }
            let peer = PeerOpener(row)
            var matches = [AgentJob]()
            if let peer {
                for job in assigned {
                    guard case .claude(_, let boundary?)? = job.send, boundary.inbox.id == id, offset >= boundary.offset,
                          let relay = job.transcriptRelay, peer.matches(message: job.attempt?.called, relay: relay, boundary: boundary) else { continue }
                    do {
                        try Self.verify(file, boundary: boundary, checkMarker: true)
                        matches.append(job)
                    } catch is CancellationError { throw CancellationError() }
                    catch { unavailable += 1 }
                }
            }
            let heard = Self.heard(row, briefs: briefs, relay: peer?.relay != nil || !matches.isEmpty)
            func identity() -> String? {
                guard row["sessionId"] == nil || SessionStory.identifier(row["sessionId"]) == id else { return nil }
                return SessionStory.identifier(row["uuid"])
            }
            let anchored = offset == floor && !page.updates
            if anchored, !heard.asks { return false }
            switch heard {
            case .asked(let words, by: let by):
                guard waken(settled: false, compacted: false) else { return false }
                draft.exchange.evidence.trace(matches)
                return close(words, by: by, at: row["timestamp"]?.nonblankString, offset: offset, ask: identity()) && !anchored
            case .woken(let label):
                guard waken(settled: false, compacted: false) else { return false }
                opener = Opener(id: identity(), label: label, at: row["timestamp"]?.nonblankString, offset: offset)
            case .nothing: draft.hear(heard, row: row)
            default:
                guard waken(settled: heard.settles(row), compacted: heard.compacts) else { return false }
                draft.hear(heard, row: row, before: offset > 0 ? Cursor(offset, opens: false).text(id) : nil)
            }
            return !anchored
        }
        func older(_ cursor: Cursor?) -> Cursor? { cursor.flatMap { $0.offset > 0 ? $0 : nil } }
        if full { return (older(resume).flatMap { $0.offset > (floor ?? 0) ? $0 : nil }, skipped) }
        let whole = scanned.before == 0 && !scanned.stopped
        let bounded = whole || lower.map { !page.updates || scanned.before <= $0 } == true
        if bounded {
            if let woke = opener, !close(nil, by: woke.label, at: woke.at, offset: woke.offset, ask: woke.id) { return (full ? older(resume) : nil, skipped) }
            if (!draft.isEmpty || page.updates && draft.hasNews), !finish(nil, by: nil, at: nil, earlier: !whole) { return (older(edge), skipped) }
            return (nil, skipped)
        }
        if !page.rows.isEmpty { return (older(edge), skipped) }
        _ = finish(nil, by: opener?.label, at: opener?.at, earlier: true)
        return (older(Cursor(walk.reached, opens: false)), skipped)
    }
}

extension SessionStory.Changed {
    mutating func claude(_ row: SessionStory.Fields, folder: String?) {
        for source in [row["toolUseResult"]?.objectValue, row].compactMap(\.self) {
            if source["structuredPatch"] != nil { file(source["filePath"]?.stringValue, in: folder) }
            if let diff = source["bashEditDiff"]?.objectValue {
                for key in ["createdFiles", "changedFiles", "deletedFiles"] {
                    for file in diff[key]?.arrayValue ?? [] {
                        self.file(file.stringValue ?? (file.objectValue?["filePath"] ?? file.objectValue?["path"])?.stringValue, in: folder)
                    }
                }
            }
            if let git = source["gitOperation"]?.objectValue {
                commit(git["commit"]?.objectValue?["sha"]?.stringValue)
                push(git["push"]?.objectValue?["branch"]?.stringValue)
            }
        }
    }
}
