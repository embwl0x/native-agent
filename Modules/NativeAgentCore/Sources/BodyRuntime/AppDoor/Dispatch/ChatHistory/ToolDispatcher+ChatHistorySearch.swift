import MindCore
import Foundation
import NativeAgentShared
import SenseCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ToolDispatcher+ChatHistorySearch.swift` | Choose the messages a search may ask, then rank them by the words filed in the history index, all in one `HistoryPicture` and stopping when the search is stopped; receipts are opened and counted for the search that asks for them. Track row precedence only for conversations spanning files |

struct ChatHistorySearchHit: Sendable {
    let score: Double
    let line: SaidLines.Line
    let sessionId: String
    let file: URL
    let messageIndex: Int
    let session: ChatHistorySessionMetadata?
    let passage: Int?
    var workContextRank = 1
}

struct ChatHistoryShownHit: Sendable {
    typealias Own = (hit: ChatHistorySearchHit, row: ChatHistorySearchRow)

    let hit: ChatHistorySearchHit
    let row: ChatHistorySearchRow
    let exchange: [ChatHistorySearchRow]
    let answer: String?
    let incomplete: Bool?
    let neighbors: [(index: Int, row: ChatHistorySearchRow)]
    let day: [ChatHistorySearchHit]
    let own: [Own]
}

struct ChatHistoryFound: Sendable {
    let sessions: Set<String>
    let hitCount: Int
    let selectableCount: Int
    let titles: [ConversationDigest]
    let page: [ChatHistorySearchHit]
    let days: [String: [ChatHistorySearchHit]]
}

struct ChatHistorySearchCall {
    let input: [String: JSONValue]
    let workContextQuery: WorkContextQuery?
    let excludingRunID: String?
    let scope: String
    let query: String
    let offset: Int
    let mode: String
    let roleFilter: String?
    let authorFilter: String?
    let attributionFilter: SearchChatHistoryArgs.AttributionFilter?
    let sessionFilter: String?
    let currentSessionId: String?
    let sessionMeta: [String: ChatHistorySessionMetadata]
    let index: ChatHistoryIndex
    let tokens: [String]
    let before: Date?
    let after: Date?
    let dayDigest: Bool
    let filtered: Bool
    let limit: Int
    let sort: String
    let telegramOwner: String?
    var unreadableSessions: Set<String> = []
    var malformedRows: Set<String> = []
    var undatedMatches: Set<String> = []
    var listingFailed = false
    var scopeResolutionFailed = false
    var archived: [String: [URL]] = [:]
    var missingArchives: Set<String> = []
    var eligible: [URL: Set<Int>] = [:]
    var titles: [ConversationDigest] = []

    var full: Bool { input["full"] == .bool(true) }
    var exactMode: Bool { mode == "exact" }
    var continuityMode: Bool { mode == "continuity" }
    var linked: Bool { !dayDigest && workContextQuery == nil && (!query.isEmpty || continuityMode || mode == "quotes") }
    var isByPhrase: Bool { exactMode || tokens.isEmpty }

    static func named(_ author: String?, _ owner: String?) -> String? {
        author != nil && author == owner ? ToolDispatcher.ownerAuthor : author
    }

    func author(_ saved: String?) -> String? { Self.named(saved, telegramOwner) }

    func isOwners(_ hit: ChatHistorySearchHit) -> Bool { hit.line.role == "user" && author(hit.line.author) == ToolDispatcher.ownerAuthor }
}


extension ToolDispatcher {
    func impl_search_chat_history(
        input: SearchChatHistoryArgs, turn: Turn, searchHits: SessionHistoryReader.SearchHits? = nil,
        reach: Reach = .mind
    ) async throws -> JSONValue {
        let found = try await searchChatHistory(input: input, turn: turn, searchHits: searchHits, reach: reach)
        return try found.answer(status: found.standing)
    }

    func searchChatHistory(
        input: SearchChatHistoryArgs, turn: Turn, searchHits: SessionHistoryReader.SearchHits? = nil,
        workContextQuery: WorkContextQuery? = nil, excludingRunID: String? = nil, reach: Reach = .mind
    ) async throws -> ChatSearch {
        let restricted = turn.untrustedSteering
        let ownSession = restricted ? try chatHistoryServingSession(turn) : nil
        var call = try chatHistorySearchCall(input: input, workContextQuery: workContextQuery,
            excludingRunID: excludingRunID, ownSession: ownSession, reach: reach)
        let (files, phase, resolvedPreviousSessionId) = try chatHistorySelect(&call)
        let picture = try call.index.picture(of: files.map(\.1))
        var sessions = Set(files.map(\.0))
        if phase == "all_sessions" {
            sessions.formUnion(call.sessionMeta.keys)
            call.unreadableSessions.formUnion(ChatHistorySessionMetadata.missingLive(call.sessionMeta, files: files, archived: call.archived))
        }
        var hits = try chatHistoryScan(&call, files, sessions: sessions, in: picture)
        let found = chatHistoryPage(call, hits: &hits, sessions: sessions)
        lazy var names = ChatTranscriptEvidenceRendering.contactNames(dataRoot: dataRoot)
        var out: [SavedMessage] = [], digests: [ConversationDigest] = [], taken = 0, used = 0
        var introduced = Set<String>()
        var quoted: [String: Set<String>] = [:]
        reading: while taken < found.page.count {
            try Task.checkCancellation()
            let next = found.page[taken..<min(taken + 500, found.page.count)]
            let shown = try chatHistoryShown(call, next, days: found.days, in: picture)
            let trust = chatHistoryTrust(call, page: shown)
            for hit in shown {
                func fits(_ row: some DoorAnswer) throws -> Bool {
                    guard reach.isCode else { return true }
                    used += try JSONValue.object(row.fields()).serializedData(pretty: false).count
                    return used <= reach.room || taken == 0
                }
                if call.dayDigest {
                    let row = chatHistoryDigest(call, hit, trust: trust)
                    guard try fits(row) else { break reading }
                    digests.append(row)
                } else {
                    var row = try chatHistoryHit(call, hit, trust: trust, turn: turn, names: names)
                    if workContextQuery == nil, !introduced.insert(hit.hit.sessionId).inserted {
                        row.sessionTitle = nil
                        row.sessionCreatedAt = nil
                    }
                    if let id = row.exchange?.replyMessageID, !quoted[hit.hit.sessionId, default: []].insert(id).inserted {
                        row.exchange?.replyQuotes = nil
                    }
                    guard try fits(row) else { break reading }
                    out.append(row)
                }
                taken += 1
            }
        }
        searchHits?.replace(with: found.page.prefix(out.count))
        for title in found.titles {
            guard out.count == found.page.count else { break }
            if reach.isCode {
                used += try JSONValue.object(title.fields()).serializedData(pretty: false).count
                if used > reach.room && taken > 0 { break }
            }
            digests.append(title)
            taken += 1
        }
        if !restricted, turn.untrustedSteering { throw Self.chatHistoryPrivacyRefusal }
        return chatHistoryResponse(call, phase: phase, found: found, hits: out, digests: digests, taken: taken, resolvedPreviousSessionId: resolvedPreviousSessionId)
    }

    private func chatHistorySearchCall(input: SearchChatHistoryArgs, workContextQuery: WorkContextQuery?,
        excludingRunID: String?, ownSession: String?, reach: Reach) throws -> ChatHistorySearchCall {
        func given(_ value: String?) -> String? {
            value?.isEmpty == false ? value : nil
        }
        let scope = input.scope ?? "all_sessions"
        let requestedSort: String = given(input.sort).map { sort in ReadOrder(sort).map { $0 == .newest ? "newest" : "oldest" } ?? sort } ?? "relevance"
        let query = (input.query ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let offset = max(0, input.offset?.wire.exactIntegerValue ?? 0)
        let mode = (given(input.mode) ?? "words")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let requestedRole = given(input.role)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let roleFilter = requestedRole == Self.ownerAuthor ? "user" : requestedRole
        let authorFilter = requestedRole == Self.ownerAuthor ? Self.ownerAuthor : given(input.author)?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let requestedSession = given(input.sessionID)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = roleFilter?.isEmpty == false || authorFilter?.isEmpty == false || input.attributionFilter != nil
        if let ownSession, scope == "previous_session" || (given(requestedSession).map { $0 != ownSession } == true) {
            throw Self.chatHistoryPrivacyRefusal
        }
        let sessionFilter = ownSession ?? requestedSession
        let currentSessionId = ownSession ?? given(input.currentSessionID)?.trimmingCharacters(in: .whitespacesAndNewlines)

        let attribution = try input.attributionFilter?.naming(AgentPeerStore(dataRoot: dataRoot).contacts(named:))
        var sessionMeta = try readChatHistorySessionMetadata()
        var archiveFailed = false
        do {
            for row in try ChatSessionRetention.archiveIndexRows(dataRoot: dataRoot).reversed() {
                guard let id = row["id"]?.stringValue, sessionMeta[id] == nil else { continue }
                sessionMeta[id] = .init(title: row["title"]?.stringValue, createdAt: row["createdAt"]?.stringValue,
                                        messageCount: row["messageCount"]?.strictInt, archived: true)
            }
        } catch { archiveFailed = true }
        let index = ChatHistoryIndex.shared(dataRoot: dataRoot)
        var terms = Set(HistoryPassages.terms(query))
        if mode != "exact", workContextQuery == nil {
            for form in RecallLexicalNormalization.lemmas(in: query).values {
                terms.formUnion(HistoryPassages.terms(form))
            }
        }
        let tokens = terms.sorted()
        func bound(_ rawText: String?, _ key: String) throws -> Date? {
            guard let rawText else { return nil }
            let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            if key == "since", let unit = text.lowercased().last,
               let seconds = ["d": 86_400.0, "h": 3_600.0, "m": 60.0][String(unit)] {
                guard let amount = Double(text.dropLast()), amount > 0, (amount * seconds).isFinite else {
                    throw AutonomyGateError.toolDenied(reason: "Chat history 'since' needs a positive duration such as 1d, 7d or 2h.")
                }
                return Date().addingTimeInterval(-amount * seconds)
            }
            guard let date = NativeTimestampFormat.parseISO8601FractionalFirst(text) ?? NativeTimestampFormat.parseCalendarDay(text) else {
                throw AutonomyGateError.toolDenied(reason: "Chat history '\(key)' must be an ISO8601 timestamp with a timezone.")
            }
            return date
        }
        let before = try bound(input.before, "before")
        let after = try [bound(input.after, "after"), bound(input.since, "since")].compactMap { $0 }.max()
        var continuation = input.wire.filter { $0.value != .string("") && $0.key != "since" }
        if let ownSession { continuation["session_id"] = .string(ownSession) }
        if let after { continuation["after"] = .string(NativeTimestampFormat.fractionalZulu(after)) }
        if let before, let after, after >= before {
            throw AutonomyGateError.toolDenied(reason: "Chat history 'after' must precede 'before'.")
        }
        let dated = before != nil || after != nil
        let oneConversation = scope != "all_sessions" || !(sessionFilter ?? "").isEmpty
        let dayDigest = !input.full && query.isEmpty && dated && !oneConversation && !filtered && mode != "quotes"
        let limit = reach.rows(input.limit?.wire.exactIntegerValue, usual: 8, most: dayDigest ? 8 : (mode == "continuity" ? 4 : 50))
        guard ["relevance", "oldest", "newest"].contains(requestedSort) else {
            throw AutonomyGateError.toolDenied(reason: "Chat history sort must be relevance, oldest, newest, or another spelling of oldest or newest first.")
        }
        let sort = query.isEmpty && requestedSort == "relevance" ? "newest" : requestedSort
        let owner = TurnRunner.telegramOwnerId(dataRoot: dataRoot)
        var call = ChatHistorySearchCall(input: continuation, workContextQuery: workContextQuery, excludingRunID: excludingRunID,
            scope: scope, query: query, offset: offset, mode: mode,
            roleFilter: roleFilter, authorFilter: ChatHistorySearchCall.named(authorFilter, owner), attributionFilter: attribution,
            sessionFilter: sessionFilter, currentSessionId: currentSessionId,
            sessionMeta: sessionMeta, index: index, tokens: tokens, before: before, after: after,
            dayDigest: dayDigest, filtered: filtered, limit: limit, sort: sort, telegramOwner: owner)
        call.listingFailed = archiveFailed
        do {
            let catalog = try ChatSessionRetention.archiveTranscriptCatalog(dataRoot: dataRoot)
            call.archived = catalog.files
            call.missingArchives = catalog.unavailableSessionIDs
        }
        catch { call.listingFailed = true }
        return call
    }

    private func chatHistorySelect(_ call: inout ChatHistorySearchCall) throws
        -> (files: [(String, URL)], phase: String, resolvedPreviousSessionId: String?) {
        let session: String
        let phase: String
        if let id = call.sessionFilter, !id.isEmpty {
            (session, phase) = (id, "explicit_session")
        } else if call.scope == "all_sessions" {
            call.unreadableSessions.formUnion(call.missingArchives)
            do { return (try ChatSessionRetention.transcriptFiles(dataRoot: dataRoot, archived: call.archived), call.scope, nil) }
            catch {
                call.listingFailed = true
                return ([], call.scope, nil)
            }
        } else {
            phase = call.scope
            let current = call.currentSessionId
            var id = current
            if phase == "previous_session", let current, !current.isEmpty {
                id = nil
                if let prior = try PriorChatSession.latest(excluding: current, dataRoot: dataRoot),
                   try PriorChatSession.sameParticipant(sessionId: current, otherSessionId: prior.id, dataRoot: dataRoot) {
                    id = prior.id
                }
            }
            guard let id, !id.isEmpty else {
                call.scopeResolutionFailed = true
                return ([], phase + "_unavailable", nil)
            }
            session = id
        }
        let files = try ChatSessionRetention.transcriptFiles(dataRoot: dataRoot, sessionId: validatedChatSessionId(session), archived: call.archived)
        if call.missingArchives.contains(session) { call.unreadableSessions.insert(session) }
        return (files, phase, phase == "previous_session" ? session : nil)
    }

    private func chatHistoryScan(_ call: inout ChatHistorySearchCall, _ files: [(String, URL)], sessions: Set<String>, in picture: HistoryPicture) throws
        -> [ChatHistorySearchHit] {
        let receipts = call.roleFilter == "tool"
        let fileCounts = files.reduce(into: [String: Int]()) { $0[$1.0, default: 0] += 1 }
        var read: [(session: String, file: URL)] = []
        for (session, file) in files {
            guard picture.read[file] != nil else {
                if call.sessionMeta[session]?.messageCount == 0, call.archived[session]?.contains(file) != true,
                   SnapshotTailOpLog.fileStamp(file) == .absent { continue }
                call.unreadableSessions.insert(session)
                continue
            }
            read.append((session, file))
        }
        let said = try receipts ? picture.receipts(in: read.map { (file: $0.file, isWhole: fileCounts[$0.session] == 1) },
                                                   after: call.after, before: call.before) : picture.said
        var firstFile: [String: URL] = [:]
        let dated = call.before != nil || call.after != nil
        typealias Candidate = (number: Int, session: String, file: URL, messageIndex: Int)
        var hits: [ChatHistorySearchHit] = []
        var candidates: [Candidate] = [], undated: [Candidate] = []
        let linked = call.linked
        for (session, file) in read {
            try Task.checkCancellation()
            for (messageIndex, saved) in (picture.read[file]?.lines ?? []).enumerated() {
                guard let number = said.place(of: saved) else { continue }
                let line = said.lines[number]
                if line.isBlank { continue }
                guard line.isMessage else {
                    call.malformedRows.insert("\(session):\(messageIndex)")
                    continue
                }
                if fileCounts[session, default: 0] > 1 {
                    guard firstFile[session + ":" + line.identity, default: file] == file else { continue }
                    firstFile[session + ":" + line.identity] = file
                }
                guard chatHistoryAsks(call, line) else { continue }
                if dated, line.instant == nil {
                    if line.hasWords { undated.append((number, session, file, messageIndex)) }
                    continue
                }
                if linked { call.eligible[file, default: []].insert(saved) }
                guard line.hasWords else { continue }
                if call.query.isEmpty {
                    hits.append(.init(score: 0, line: line, sessionId: session, file: file, messageIndex: messageIndex,
                                      session: call.sessionMeta[session], passage: nil))
                } else { candidates.append((number, session, file, messageIndex)) }
            }
        }
        func matches(_ candidates: [Candidate]) throws -> [(at: Candidate, own: ChatHistoryScore)] {
            guard !candidates.isEmpty else { return [] }
            var asked = [Bool](repeating: false, count: said.lines.count)
            for candidate in candidates { asked[candidate.number] = true }
            let scores = try chatHistoryScores(call, said, asked: asked, receipts: receipts, in: picture)
            return candidates.compactMap { at in
                guard let own = scores[at.number] else { return nil }
                return (at: at, own: own)
            }
        }
        if !call.query.isEmpty { undated = try matches(undated).map(\.at) }
        for missing in undated { call.undatedMatches.insert("\(missing.session):\(missing.messageIndex)") }
        if call.query.isEmpty { return hits }
        let matched = try matches(candidates)
        var tools: [String: [String: Set<String>]] = [:]
        if call.workContextQuery != nil {
            let matchedSessions = Set(matched.map(\.at.session))
            tools = try picture.toolsByRun(in: read.filter { matchedSessions.contains($0.session) })
        }
        let scoped = dated || call.filtered
        let titled = scoped ? Set(read.filter { call.eligible[$0.file] != nil }.map(\.session)) : sessions
        call.titles = chatHistoryTitles(call, sessions: titled)
        return matched.map { at, own in
            let line = said.lines[at.number]
            return ChatHistorySearchHit(score: own.score, line: line,
                sessionId: at.session, file: at.file, messageIndex: at.messageIndex, session: call.sessionMeta[at.session], passage: own.passage,
                workContextRank: call.workContextQuery == nil ? 1
                    : Self.workContextActivityRank(line.runId.flatMap { tools[at.session]?[$0] } ?? []))
        }
    }

    private typealias ChatHistoryScore = (score: Double, passage: Int?)

    func chatHistoryAsks(_ call: ChatHistorySearchCall, _ line: SaidLines.Line) -> Bool {
        if ContactThread.Line.original(line.messageId) != nil { return false }
        if let run = call.excludingRunID, line.runId == run { return false }
        if let role = call.roleFilter, !role.isEmpty, line.role != role { return false }
        if let author = call.authorFilter, !author.isEmpty, call.author(line.author)?.lowercased() != author { return false }
        if call.attributionFilter?.matches(line.attribution) == false { return false }
        guard let instant = line.instant else { return true }
        return call.before.map { instant < $0 } != false && call.after.map { instant > $0 } != false
    }

    private func chatHistoryScores(_ call: ChatHistorySearchCall, _ said: SaidLines, asked: [Bool], receipts: Bool,
                                   in picture: HistoryPicture) throws -> [Int: ChatHistoryScore] {
        func texts(_ places: some Collection<Int>) throws -> [Int: String] {
            let rows = try picture.rows(places.map { said.lines[$0].number }, receipts: receipts)
            return places.reduce(into: [:]) { $0[$1] = rows[said.lines[$1].number]?.searchable }
        }
        func judged(holding words: [String: Double], atLeast needed: Double, _ judge: (String) -> Double) throws -> [Int: ChatHistoryScore] {
            var pieces: [String: Double] = [:], needed = needed
            for (word, weight) in words {
                if let piece = HistoryPassages.piece(of: word) { pieces[piece, default: 0] += weight } else { needed -= weight }
            }
            let held = try receipts ? asked
                : picture.passages(for: Array(pieces.keys), parts: true).rows(holding: pieces, atLeast: needed, among: asked)
            let places = held.indices.filter { held[$0] }
            var scores: [Int: ChatHistoryScore] = [:]
            for start in stride(from: 0, to: places.count, by: 256) {
                for (place, text) in try texts(places[start..<min(start + 256, places.count)]) {
                    let score = judge(text)
                    if score > 0 { scores[place] = (score, nil) }
                }
            }
            return scores
        }
        if let work = call.workContextQuery {
            return try judged(holding: work.weights, atLeast: WorkContextQuery.about) { work.score($0) }
        }
        if call.isByPhrase {
            let phrase = call.query
            let words = Dictionary(uniqueKeysWithValues: call.tokens.map { ($0, 1.0) })
            return try judged(holding: words, atLeast: Double(words.count)) { $0.range(of: phrase, options: .caseInsensitive) != nil ? 1 : 0 }
        }
        var passages = HistoryPassages()
        if receipts {
            for start in stride(from: 0, to: asked.count, by: 256) {
                let places = start..<min(start + 256, asked.count), read = try texts(places.filter { asked[$0] })
                passages.admit(places.map { read[$0] ?? "" }.inParallel { HistoryPassages.Words($0) })
            }
        } else { passages = try picture.passages(for: call.tokens, parts: true) }
        try Task.checkCancellation()
        return HistoryPassages.best(for: call.tokens, in: [(passages, asked)], parts: true).reduce(into: [:]) { $0[$1.row] = ($1.score, $1.passage) }
    }

    private func chatHistoryTitles(_ call: ChatHistorySearchCall, sessions: Set<String>) -> [ConversationDigest] {
        guard !call.query.isEmpty, call.workContextQuery == nil else { return [] }
        let titles = sessions.sorted().compactMap { session in
            call.sessionMeta[session]?.title.map { ConversationDigest(sessionID: session, title: BridgeRoutingPrefix.stripping($0)) }
        }
        if call.isByPhrase {
            return titles.filter { $0.title?.range(of: call.query, options: .caseInsensitive) != nil }
        }
        var passages = HistoryPassages()
        passages.admit(titles.map { HistoryPassages.Words($0.title ?? "") })
        let asked = [Bool](repeating: true, count: titles.count)
        return HistoryPassages.best(for: call.tokens, in: [(passages, asked)], parts: true).sorted {
            $0.score == $1.score ? $0.row < $1.row : $0.score > $1.score
        }.map { titles[$0.row] }
    }

    private static func workContextActivityRank(_ tools: Set<String>) -> Int {
        let historyTools: Set<String> = [
            "work_context", "artifact_find", "search_chat_history", "session_search",
            "read_chat_message", "recall_memory", "recall_search", "context_lookup", "studio_recall"
        ]
        if !tools.isDisjoint(with: historyTools) { return 2 }
        let historicalDiscoveryReceiptNames: Set<String> = ["tool_catalog", "tool_load", "list_tools", "tool_result_page"]
        return tools.subtracting(historicalDiscoveryReceiptNames).isEmpty ? 1 : 0
    }

    static func chatHistoryQueryDays(_ query: String) -> Set<Date>? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else { return nil }
        let calendar = Calendar.current, today = calendar.startOfDay(for: Date())
        var spoken = calendar
        spoken.locale = UserLocale.current
        let weekdays = spoken.weekdaySymbols
        let days = detector.matches(in: query, range: NSRange(query.startIndex..., in: query)).compactMap { match -> Date? in
            guard let date = match.date, let range = Range(match.range, in: query) else { return nil }
            let day = calendar.startOfDay(for: date), said = query[range]
            guard day > today else { return day }
            let numbers = said.split { !$0.isNumber }.compactMap { Int($0) }
            guard numbers.contains(calendar.component(.day, from: day)) else {
                return weekdays.contains { said.localizedCaseInsensitiveContains($0) } ? calendar.date(byAdding: .weekOfYear, value: -1, to: day) : nil
            }
            return numbers.contains(calendar.component(.year, from: day)) ? nil : calendar.date(byAdding: .year, value: -1, to: day)
        }
        return days.isEmpty ? nil : Set(days)
    }

    func chatHistoryPreview(content: String, query: String, tokens: [String], passage: Int? = nil, maxChars: Int = 360) -> String {
        func compacted(_ text: Substring) -> String {
            text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        }
        let compact = compacted(content[...])
        guard compact.prefix(maxChars).endIndex != compact.endIndex else { return compact }
        func place(of words: String, in range: Range<String.Index>? = nil) -> Range<String.Index>? {
            compact.range(of: words, options: [.caseInsensitive, .diacriticInsensitive], range: range)
        }
        func words(in passage: Range<String.Index>) -> Range<String.Index> {
            place(of: query, in: passage) ?? tokens.sorted { $0.count > $1.count }.lazy.compactMap { place(of: $0, in: passage) }.first ?? passage
        }
        let won = passage.flatMap { HistoryPassages.range(of: $0, in: content) }.map { won in
            let start = compact.index(compact.startIndex, offsetBy: compacted(content[..<won.lowerBound]).count, limitedBy: compact.endIndex) ?? compact.endIndex
            return start..<(compact.index(start, offsetBy: compacted(content[won]).count, limitedBy: compact.endIndex) ?? compact.endIndex)
        }
        let phrase = compacted(query[...])
        let anchorOffset: Int
        if let won { anchorOffset = compact.distance(from: compact.startIndex, to: words(in: won).lowerBound) }
        else if let range = content.range(of: query, options: .caseInsensitive) {
            anchorOffset = compacted(content[..<range.lowerBound]).count
        } else {
            let range = place(of: phrase) ?? HistoryPassages.passage(of: compact, for: tokens, parts: true).map(words)
            anchorOffset = range.map { compact.distance(from: compact.startIndex, to: $0.lowerBound) } ?? 0
        }
        let startOffset = max(0, anchorOffset - min(maxChars / 4, max(0, maxChars - phrase.count)))
        let start = compact.index(compact.startIndex, offsetBy: startOffset)
        let end = compact.index(start, offsetBy: maxChars, limitedBy: compact.endIndex) ?? compact.endIndex
        var snippet = String(compact[start..<end])
        if startOffset > 0 { snippet = "... " + snippet }
        if end < compact.endIndex { snippet += " ..." }
        return snippet
    }
}
