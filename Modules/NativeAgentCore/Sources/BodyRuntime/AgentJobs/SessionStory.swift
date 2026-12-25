import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `SessionStory.swift` | The one shape a read of another agent's session answers in: its head, its exchanges newest first, and the page they fill |

enum SessionStory {
    typealias Fields = [String: JSONValue]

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

    struct Exchange: Sendable {
        var at: String?
        var asked: SessionWords?
        var by: String?
        var also: [Said] = []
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

        fileprivate func row(answerBytes: Int?, alone: Bool = false, asks: Int = 10) -> (row: SessionExchange, cut: Bool) {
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
            put(\.why, \.whyClipped, why, asks == .max ? .max : 300)
            put(\.question, \.questionClipped, question, brief ? 300 : asks == .max ? .max : 2_000)
            guard let answerBytes else {
                if let words = (answer ?? lastSaid)?.text {
                    let line = SessionStory.cut(words.split(whereSeparator: \.isNewline).first { $0.contains { !$0.isWhitespace } } ?? "", 300)
                    row[keyPath: said] = line.text
                    if line.text.utf8.count < words.trimmingCharacters(in: .whitespacesAndNewlines).utf8.count { row[keyPath: saidCut] = true }
                }
                if !also.isEmpty { row.alsoAskedMore = also.count }
                row.cursor = cursor
                return (row, true)
            }
            put(said, saidCut, answer ?? lastSaid, answer == nil && !alone ? min(answerBytes, 2_000) : answerBytes)
            if !also.isEmpty {
                row.alsoAsked = also.prefix(asks).map { said -> SessionExchange.Also in
                    let kept = SessionStory.clip(said.words.told, most(1_500))
                    if kept.cut { cut = true }
                    return .init(text: kept.text, at: said.at, textClipped: kept.cut ? true : nil, with: said.words.with.isEmpty ? nil : said.words.with)
                }
                if also.count > asks { row.alsoAskedMore = also.count - asks; cut = true }
            }
            if !notices.isEmpty { row.alsoHeard = notices.sorted { $0.key < $1.key }.map { $0.value == 1 ? $0.key : "\($0.key) ×\($0.value)" } }
            row.changed = changed.told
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
                throw JobRefusal("Use through from the same session as since.")
            }
            anchor = parts[1]
            check = parts[2]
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
        private var used = 0
        private(set) var rows: [SessionExchange] = []
        private(set) var clipped = false

        init(room: Room, limit: Int, updates: Bool = false) {
            self.updates = updates
            self.room = room
            self.limit = limit
        }

        var opensWhole: Bool { updates || room.changesOnly || rows.isEmpty || room.forProgram || used < room.bytes / 2 }
        var full: Bool { rows.count >= limit }

        mutating func take(_ exchange: Exchange) -> Bool {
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
                brief.row.changed = exchange.changed.told
                if let added = exchange.also.last {
                    let kept = SessionStory.clip(added.words.line, 300)
                    brief.row.alsoAsked = [.init(text: kept.text, at: added.at, textClipped: kept.cut ? true : nil, with: nil)]
                    brief.row.alsoAskedMore = exchange.also.count > 1 ? exchange.also.count - 1 : nil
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
            let texts = [exchange.answer ?? exchange.lastSaid] + (alone ? [exchange.asked?.told] + exchange.also.map(\.words.told) : [])
            let longest = texts.compactMap { $0?.text.utf8.count }.max() ?? 400
            while true {
                let told = exchange.row(answerBytes: bytes, alone: alone, asks: room.forProgram ? .max : 10)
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

    static func news(_ fields: Fields, previous: Fields?) -> String? {
        var news: Fields = [:]
        for key in ["standing", "question", "waiting_for", "needs_action", "standing_unavailable", "jobs_unavailable", "skipped_rows", "detail"] {
            if let value = fields[key], value != previous?[key] { news[key] = value }
        }
        if fields["pickup"] != previous?["pickup"] { news["pickup"] = fields["pickup"] ?? .array([]) }
        if fields["exchanges"]?.arrayValue?.isEmpty == false {
            news["exchanges"] = fields["exchanges"]
            news["next_cursor"] = fields["next_cursor"]
            news["standing"] = fields["standing"]
        }
        guard !news.isEmpty else { return nil }
        return try? JSONValue.object(news).serialize(pretty: false)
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
