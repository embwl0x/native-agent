import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `SessionStory.swift` | Shared coding session identifiers, result fields and paged stories. |

enum SessionStory {
    typealias Fields = [String: JSONValue]

    static func identifier(_ value: JSONValue?) -> String? {
        guard let raw = value?.stringValue, let id = UUID(uuidString: raw),
              id.uuidString.lowercased() == raw.lowercased() else { return nil }
        return id.uuidString.lowercased()
    }

    static func told(_ answer: some DoorAnswer, _ status: String, effects: String) throws -> Fields {
        try answer.fields().merging(["status": .string(status), "effects": .string(effects)]) { $1 }
    }

    static func shortID(_ value: JSONValue?) -> String? {
        guard let id = value?.nonblankString, id.utf8.count < 36, id.first?.isHexDigit == true,
              id.allSatisfy({ $0.isHexDigit || $0 == "-" }) else { return nil }
        return id.lowercased()
    }

    static let throughNativeAgent = "NativeAgent"

    enum Standing: String, Sendable {
        case working
        case waiting = "waiting on the user"
        case idle
        case closed = "not open"
        case failed = "in an error state"
        case resting = "out of usage for now"
        case unknown
    }

    struct Head: Sendable {
        var title: String?
        var folder: String?
        var model: String?
        var began: String?
        var moved: String?
        var standing = Standing.unknown

        var words: (title: String?, folder: String?, model: String?) {
            func kept(_ text: String?, _ bytes: Int) -> String? { text.map { SessionStory.clip(Told($0), bytes).text } }
            return (kept(title, 480), kept(folder, 1_440), kept(model, 120))
        }
    }

    enum Ending: String, Sendable {
        case answered
        case stopped
        case failed
        case going = "still going"
        case waiting = "waiting on the user"
        case unrecorded = "no ending recorded"
        case open = "no answer yet"
        case unasked = "no answer asked for"
        case passed = "passed over: the conversation went on without an answer"
        case later = "may go on in the newer part"
    }

    struct Said: Sendable {
        let at: String?
        let words: SessionWords
    }

    struct Changed: Sendable {
        private struct Names {
            private(set) var seen = Set<String>()
            private(set) var shown: [String] = []
            var more: Int { seen.count - shown.count }

            mutating func add(_ name: String) {
                if seen.insert(name).inserted, shown.count < 20 { shown.append(name) }
            }
        }

        private var files = Names()
        private var commits = [String]()
        private var pushed = Names()
        var cut: Bool { files.more + pushed.more > 0 }

        mutating func file(_ path: String?, in folder: String?) {
            guard let path, !path.isEmpty else { return }
            files.add(folder.flatMap { path.hasPrefix($0 + "/") ? String(path.dropFirst($0.count + 1)) : nil } ?? path)
        }

        mutating func commit(_ sha: String?) {
            guard let sha, !sha.isEmpty else { return }
            let name = Projects.Git.validID(sha) ? sha.lowercased() : String(sha.prefix(10))
            if !commits.contains(name) { commits.append(name) }
        }

        mutating func push(_ branch: String?) {
            guard let branch, !branch.isEmpty else { return }
            pushed.add(branch)
        }

        var paths: [String] { files.seen.sorted().filter { Told($0).text == $0 } }

        var recorded: SessionExchange.Changed? {
            guard var result = told else { return nil }
            if !files.seen.isEmpty { result.files = files.seen.sorted().map { Told($0).text } }
            if !pushed.seen.isEmpty { result.pushed = pushed.seen.sorted().map { Told($0).text } }
            result.filesMore = nil
            result.pushedMore = nil
            return result
        }

        var told: SessionExchange.Changed? {
            guard !commits.isEmpty || !files.shown.isEmpty || !pushed.shown.isEmpty else { return nil }
            func shown(_ all: Names) -> [String]? { all.shown.isEmpty ? nil : all.shown.map { SessionStory.clip(Told($0), 300).text } }
            func more(_ all: Names) -> Int? { all.more > 0 ? all.more : nil }
            return .init(files: shown(files), filesMore: more(files), commits: commits.isEmpty ? nil : commits.map { Told($0).text },
                         pushed: shown(pushed), pushedMore: more(pushed))
        }
    }

    struct Line: Sendable {
        let at: String?
        var asked: SessionWords? = nil
        var said: Told? = nil
        var saidAt: String? = nil
        var before: String? = nil

        fileprivate func told(_ most: Int, within room: Int, shrinks: Bool) -> (row: SessionExchange.Also, size: Int)? {
            guard let words = asked?.told ?? said else { return nil }
            let next = asked == nil ? nil : said
            var bytes = min(most, max(words.text.utf8.count, next?.text.utf8.count ?? 0))
            while true {
                let text = SessionStory.clip(words, bytes), reply = next.map { SessionStory.clip($0, bytes) }
                let with = asked?.with ?? []
                let row = SessionExchange.Also(text: text.text, at: at, textClipped: text.cut ? true : nil, with: with.isEmpty ? nil : with,
                                               saidNext: reply?.text, saidNextClipped: reply?.cut == true ? true : nil)
                var alone = SessionExchange()
                alone.during = [row]
                let size = SessionStory.size(alone)
                if size <= room { return (row, size) }
                guard shrinks, bytes > 200 else { return nil }
                bytes = bytes * 3 / 4
            }
        }
    }

    struct Trail: Sendable {
        private(set) var lines: [Line] = []

        init() {}

        init(asked: [Said]) { lines = asked.reversed().map { Line(at: $0.at, asked: $0.words) } }

        var asked: [Line] { lines.filter { $0.asked != nil } }

        mutating func said(_ words: String, at: String?, before: String? = nil) {
            lines.append(Line(at: at, said: Told(words), saidAt: at, before: before))
        }

        mutating func asked(_ words: SessionWords, at: String?, before: String? = nil) {
            let next = lines.last?.asked == nil ? lines.popLast() : nil
            lines.append(Line(at: at, asked: words, said: next?.said, saidAt: next?.saidAt, before: before))
        }

        func glimpse(on row: inout SessionExchange) {
            let said = lines.filter { $0.said != nil }
            guard !said.isEmpty else { return }
            row.during = said.prefix(4).reversed().compactMap { Line(at: $0.saidAt, said: $0.said).told(320, within: .max, shrinks: false)?.row }
            if said.count > 4 {
                row.duringMore = said.count - 4
                row.earlierCursor = said[3].before
            }
        }

        fileprivate func tell(on row: inout SessionExchange, finished: Bool, each: Int, room: Int, since: Date?) -> Bool {
            let lines = finished ? asked : self.lines
            var left = room, shown = 0, cut = false
            var asks: [SessionExchange.Also] = [], during: [SessionExchange.Also] = []
            for line in lines {
                if !finished, let since, let at = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(line.saidAt ?? line.at), at < since { break }
                guard let told = line.told(each, within: left, shrinks: shown == 0) else { break }
                if line.asked == nil { during.append(told.row) } else { asks.append(told.row) }
                cut = cut || told.row.textClipped == true || told.row.saidNextClipped == true
                left -= told.size
                shown += 1
            }
            if !asks.isEmpty { row.alsoAsked = asks.reversed() }
            if !during.isEmpty { row.during = during.reversed() }
            let rest = lines.dropFirst(shown)
            guard !rest.isEmpty else { return cut }
            let asked = rest.count(where: { $0.asked != nil }), said = rest.count(where: { $0.said != nil })
            if asked > 0 { row.alsoAskedMore = asked }
            if !finished, said > 0 { row.duringMore = said }
            if shown > 0 { row.earlierCursor = lines[shown - 1].before }
            return true
        }
    }

    struct Exchange: Sendable {
        var trail = Trail()
        var endedAt: String?
        var at: String?
        var asked: SessionWords?
        var by: String?
        var notices: [String: Int] = [:]
        var answer: Told?
        var lastSaid: Told?
        var question: Told?
        var ended = Ending.unrecorded
        var why: Told?
        var seconds: Double?
        var changed = Changed()
        var beganEarlier = false
        var cursor: String?
        var evidence = SessionExchange()

        var latest: String {
            var parts = [ended.rawValue]
            if let by { parts.append("from " + by) }
            if let said = why ?? question ?? answer ?? lastSaid { parts.append(AgentScreen.clip(said.text, 180)) }
            if let made = changed.told {
                if let commits = made.commits { parts.append("committed " + AgentScreen.clip(commits.map { String($0.prefix(10)) }.joined(separator: ", "), 80)) }
                if let pushed = made.pushed { parts.append("pushed " + AgentScreen.clip(pushed.joined(separator: ", "), 80)) }
                if let files = made.files, let first = files.first {
                    let more = files.count + (made.filesMore ?? 0) - 1
                    parts.append(AgentScreen.clip(first, 80) + (more == 0 ? "" : " +\(more)"))
                }
            }
            return parts.joined(separator: " · ")
        }

        fileprivate func row(answerBytes: Int?, alone: Bool = false, program: Bool = false, room: Int = 0, since: Date? = nil) -> (row: SessionExchange, cut: Bool) {
            var row = evidence
            var cut = false
            func put(_ field: WritableKeyPath<SessionExchange, String?>, _ mark: WritableKeyPath<SessionExchange, Bool?>, _ text: Told?, _ bytes: Int) {
                guard let text, !text.text.isEmpty else { return }
                let kept = SessionStory.clip(text, bytes)
                row[keyPath: field] = kept.text
                if kept.cut { row[keyPath: mark] = true; cut = true }
            }
            let brief = answerBytes == nil
            let said: WritableKeyPath<SessionExchange, String?> = answer == nil ? \.lastSaid : \.answer
            let saidCut: WritableKeyPath<SessionExchange, Bool?> = answer == nil ? \.lastSaidClipped : \.answerClipped
            func most(_ bytes: Int) -> Int { alone ? max(answerBytes ?? 0, bytes) : bytes }
            row.at = at
            row.ended = ended.rawValue
            row.tookSeconds = seconds.flatMap { (0..<1e9).contains($0) ? Int($0.rounded()) : nil }
            row.askedBy = by
            if beganEarlier { row.beganEarlier = true }
            put(\.asked, \.askedClipped, asked?.told, brief ? 400 : most(6_000))
            if let with = asked?.with, !with.isEmpty { row.askedWith = with }
            put(\.why, \.whyClipped, why, program ? .max : 300)
            put(\.question, \.questionClipped, question, brief ? 300 : program ? .max : 2_000)
            guard let answerBytes else {
                if let words = (answer ?? lastSaid)?.text {
                    let line = SessionStory.cut(words.split(whereSeparator: \.isNewline).first { $0.contains { !$0.isWhitespace } } ?? "", 300)
                    row[keyPath: said] = line.text
                    if line.text.utf8.count < words.trimmingCharacters(in: .whitespacesAndNewlines).utf8.count { row[keyPath: saidCut] = true }
                }
                let asked = trail.asked.count
                if asked > 0 { row.alsoAskedMore = asked }
                row.cursor = cursor
                return (row, true)
            }
            put(said, saidCut, answer ?? lastSaid, answer == nil && !alone ? min(answerBytes, 2_000) : answerBytes)
            if !notices.isEmpty { row.alsoHeard = notices.sorted { $0.key < $1.key }.map { $0.value == 1 ? $0.key : "\($0.key) ×\($0.value)" } }
            row.changed = changed.told
            let left = room - SessionStory.size(row) - 300
            if trail.tell(on: &row, finished: answer != nil, each: most(1_500), room: alone ? left : min(left, room / 3), since: since) { cut = true }
            cut = cut || changed.cut
            if cut { row.cursor = cursor }
            return (row, cut)
        }
    }

    struct Position {
        let anchor: String
        let check: String

        init(_ value: JSONValue, session: String) throws {
            let parts = value.nonblankString?.components(separatedBy: ":") ?? []
            guard parts.count == 3, parts[0] == session, !parts[1].isEmpty, !parts[2].isEmpty else {
                throw JobRefusal("since takes a local day, an ISO time, a length like 2h, or the through an earlier reading of this session gave.")
            }
            anchor = parts[1]
            check = parts[2]
        }

        static func since(_ value: JSONValue?, session: String) throws -> (mark: JSONValue?, from: Date?) {
            guard let value, let text = value.nonblankString else { return (nil, nil) }
            if !text.hasPrefix(session + ":") {
                if let date = TraceFilters.time(text, end: false) { return (nil, date) }
            }
            _ = try Position(value, session: session)
            return (value, nil)
        }

        static func text(session: String, anchor: String, check: String) -> String {
            "\(session):\(anchor):\(check)"
        }
    }

    enum FileChanges: TurnPart { static let unset = false }

    struct Room: Sendable {
        static let open = Room(bytes: .max, forProgram: false)
        let bytes: Int
        let forProgram: Bool
        var changesOnly = false
    }

    struct Page {
        private let room: Room
        private let limit: Int
        let updates: Bool
        let previous: Ask?
        private let from: Date?
        private(set) var past = false
        private(set) var head: (id: String, offset: UInt64?)?
        private(set) var earlierAsk: SessionExchange?
        private var used = 0
        private(set) var rows: [SessionExchange] = []
        private(set) var clipped = false

        init(room: Room, limit: Int, updates: Bool = false, previous: Ask? = nil, from: Date? = nil) {
            self.from = from
            self.previous = previous
            self.updates = updates
            self.room = room
            self.limit = limit
        }

        var hears: Bool { seeking || (opensWhole && !room.changesOnly) }
        var opensWhole: Bool { updates || room.changesOnly || rows.isEmpty || room.forProgram || used < room.bytes / 2 }
        var full: Bool { rows.count >= limit }

        var seeking: Bool {
            guard let previous, let head else { return false }
            return head.id != previous.id && earlierAsk == nil
        }

        mutating func take(_ story: Exchange, id: String? = nil, offset: UInt64? = nil, unchanged: Bool = false) -> Bool {
            var exchange = story
            if rows.isEmpty, let id { head = (id, offset) }
            if let previous, previous.id == id, previous.offset == offset {
                if updates || seeking {
                    exchange.trail.glimpse(on: &exchange.evidence)
                    exchange.evidence.endedAt = exchange.endedAt
                }
                if seeking {
                    var row = exchange.row(answerBytes: nil).row
                    row.cursor = nil
                    if let words = exchange.answer {
                        let kept = SessionStory.clip(words, 960)
                        row.answer = kept.text
                        row.answerClipped = kept.cut ? true : nil
                    }
                    earlierAsk = row
                }
            }
            if unchanged { return true }
            if let from, exchange.ended != .going, exchange.ended != .waiting, let last = exchange.endedAt ?? exchange.at,
               let at = NativeTimestampFormat.parseISO8601FractionalFirst(last), at < from {
                past = true
                return false
            }
            guard !full else { return false }
            let left = room.bytes - used
            if room.changesOnly {
                var row = SessionExchange()
                row.at = exchange.at
                let paths = exchange.changed.paths
                if !paths.isEmpty { row.changed = .init(files: paths) }
                let size = SessionStory.size(row)
                guard size <= left || rows.isEmpty else { return false }
                keep(row, exchange.beganEarlier, size)
                return true
            }
            if !updates, opensWhole, let whole = whole(exchange, left) {
                keep(whole.row, whole.cut, whole.size)
                return true
            }
            guard updates || !room.forProgram || rows.isEmpty else { return false }
            var brief = exchange.row(answerBytes: nil)
            if updates {
                if let previous, previous.id == id, previous.offset == offset, let answer = exchange.answer {
                    let kept = SessionStory.clip(answer, 960)
                    brief.row.answer = kept.text
                    brief.row.answerClipped = kept.cut ? true : nil
                }
                brief.row.changed = exchange.changed.told
                let asked = exchange.trail.asked
                if let added = asked.first, let words = added.asked {
                    let kept = SessionStory.clip(words.line, 300)
                    brief.row.alsoAsked = [.init(text: kept.text, at: added.at, textClipped: kept.cut ? true : nil, with: nil)]
                    brief.row.alsoAskedMore = asked.count > 1 ? asked.count - 1 : nil
                }
                if !exchange.notices.isEmpty { brief.row.alsoHeard = exchange.notices.keys.sorted() }
            }
            let size = SessionStory.size(brief.row)
            guard size <= left || rows.isEmpty else { return false }
            keep(brief.row, brief.cut, size)
            return true
        }

        private func whole(_ exchange: Exchange, _ left: Int) -> (row: SessionExchange, cut: Bool, size: Int)? {
            var bytes = rows.isEmpty ? left : .max
            let alone = limit == 1 || room.forProgram
            let texts = [exchange.answer ?? exchange.lastSaid] + (alone ? [exchange.asked?.told] : [])
            let longest = texts.compactMap { $0?.text.utf8.count }.max() ?? 400
            while true {
                let told = exchange.row(answerBytes: bytes, alone: alone, program: room.forProgram, room: left, since: from)
                let size = SessionStory.size(told.row)
                if size <= left { return (told.row, told.cut, size) }
                guard rows.isEmpty, bytes > 400 else { return nil }
                bytes = min(bytes, longest) * 3 / 4
            }
        }

        private mutating func keep(_ row: SessionExchange, _ cut: Bool, _ size: Int) {
            rows.append(row)
            used += size + 1
            clipped = clipped || cut
        }
    }

    static func follows(_ action: String, _ args: Fields) -> Bool {
        (action == "claude.read" || action == "codex.read") && args["cursor"] == nil && args["client_id"] == nil && args["after"] == nil
    }

    static func news(_ fields: Fields, previous: Fields?, following ask: Ask?) -> String? {
        var news: Fields = [:]
        for key in ["standing", "question", "waiting_for", "needs_action", "standing_unavailable", "jobs_unavailable", "skipped_rows", "detail"] {
            if let value = fields[key], value != previous?[key] { news[key] = value }
        }
        if fields["pickup"] != previous?["pickup"] { news["pickup"] = fields["pickup"] ?? .array([]) }
        let earlier = fields["earlier_ask"]?.objectValue
        let exchanges = fields["exchanges"]?.arrayValue
        if let current = exchanges?.first?.objectValue,
           earlier != nil || (ask != nil && exchanges?.count == 1 && fields["detail"] == nil) {
            let matched = earlier ?? current
            var lines: [String]
            if let earlier {
                lines = ["Earlier ask · " + report(earlier, room: 860), "Now · " + report(current, room: 420)]
            } else {
                lines = [report(current, room: 1_280)]
                news["standing"] = fields["standing"]
                news["next_cursor"] = fields["next_cursor"]
                for key in ["changed", "also_heard", "also_asked_more", "began_earlier", "asked_with", "took_seconds", "turn"] {
                    news[key] = current[key]
                }
            }
            for key in ["during_more", "earlier_cursor"] { news[key] = matched[key] }
            if !news.isEmpty, let rest = try? JSONValue.object(news).serialize(pretty: false) { lines.append(rest) }
            if let during = matched["during"], let text = try? during.serialize(pretty: false) {
                lines.append((earlier == nil ? "During the ask · " : "During the earlier ask · ") + text)
            }
            return lines.joined(separator: "\n")
        }
        if exchanges?.isEmpty == false {
            news["exchanges"] = fields["exchanges"]
            news["next_cursor"] = fields["next_cursor"]
            news["standing"] = fields["standing"]
        }
        guard !news.isEmpty else { return nil }
        return try? JSONValue.object(news).serialize(pretty: false)
    }

    private static func report(_ row: Fields, room: Int) -> String {
        func text(_ key: String) -> String? {
            guard let words = row[key]?.nonblankString else { return nil }
            return words + (row[key + "_clipped"] == .bool(true) ? "…" : "")
        }
        var parts: [String] = []
        if let at = text("at") { parts.append(at) }
        if let request = text("asked") ?? text("asked_by") { parts.append(AgentScreen.clip(request, 170)) }
        parts.append(text("ended") ?? Ending.unrecorded.rawValue)
        if let at = text("ended_at") { parts.append(at) }
        if let added = JSONValue.objectArray(row["also_asked"]).last?["text"]?.nonblankString {
            parts.append("added " + AgentScreen.clip(added, 100))
        }
        if let why = text("why") { parts.append(why) }
        if let question = text("question") { parts.append(question) }
        if let result = text("answer") {
            parts.append(text("completion") == "unconfirmed" ? "unconfirmed · " + result : result)
        } else if let last = text("last_said") { parts.append("last said " + last) }
        return AgentScreen.clip(parts.joined(separator: " · "), room)
    }

    static func size(_ answer: some DoorAnswer) -> Int { (try? answer.fields()).map { size($0) } ?? .max }

    static func size(_ fields: Fields) -> Int {
        (try? JSONValue.object(fields).serialize(pretty: false).utf8.count) ?? .max
    }

    static func room(_ turn: Turn, beside: Int = 0) -> Room {
        let page = turn.reach.isCode ? turn.reach.room : turn[AnswerRoomPart.self]?.allowance.share ?? ProviderToolResultPage.defaultMaxUTF8Bytes
        return Room(bytes: max(6_000, page - 4_000 - beside), forProgram: turn.reach.isCode, changesOnly: turn[FileChanges.self])
    }

    static func limit(_ input: Fields, _ room: Room) throws -> Int {
        let most = room.forProgram ? Int(Int32.max) : 100
        guard input["limit"] != nil else { return most }
        guard let count = input["limit"]?.exactIntegerValue, count >= 1 else { throw JobRefusal("Use a limit of 1 or more exchanges.") }
        return min(count, most)
    }

    static func clip(_ told: Told, _ bytes: Int) -> (text: String, cut: Bool) { cut(told.text[...], bytes) }

    private static func cut(_ text: Substring, _ bytes: Int) -> (text: String, cut: Bool) {
        guard text.utf8.count > bytes else { return (String(text), false) }
        var end = text.startIndex, used = 0
        while end < text.endIndex {
            let next = text.index(after: end)
            used += text.utf8.distance(from: end, to: next)
            guard used <= bytes else { break }
            end = next
        }
        return (String(text[..<end]), true)
    }

    static func stamp(seconds: Double?) -> String? {
        guard let seconds, seconds > 0, seconds < Date.distantFuture.timeIntervalSince1970 else { return nil }
        return NativeTimestampFormat.plainZulu(Date(timeIntervalSince1970: seconds))
    }

    static func since(_ start: String?, _ end: String?) -> Double? {
        guard let from = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(start),
              let to = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(end), to >= from else { return nil }
        return to.timeIntervalSince(from)
    }

    static func pick(_ search: String, titles: [String?]) -> (index: Int, why: String)? {
        if titles.count == 1 { return (0, "the only match") }
        let exact = titles.indices.filter { titles[$0]?.compare(search, options: .caseInsensitive) == .orderedSame }
        return exact.count == 1 ? (exact[0], "the only one with exactly that title") : nil
    }
}
