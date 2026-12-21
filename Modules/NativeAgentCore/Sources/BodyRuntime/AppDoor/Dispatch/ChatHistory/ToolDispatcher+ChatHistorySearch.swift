import MindCore
import Foundation
import NativeAgentShared
import SenseCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ToolDispatcher+ChatHistorySearch.swift` | Track row precedence only for conversations spanning files and filter before ranking |

struct ChatHistorySearchHit: Sendable {
    var score: Double
    var runId: String?
    var workContextRank = 1
    var sessionId: String
    var file: URL
    var sessionTitle: String?
    var sessionCreatedAt: String?
    var role: String
    var author: String?
    var authorRoute: String?
    var timestamp: String
    var timestampInstant: Date?
    var messageId: String?
    var messageIndex: Int
    var row: ChatHistorySearchRow
    var neighbors: [ChatHistorySearchRow]
    var peer: String?
}

final class ChatHistorySearchCall {
    let input: [String: JSONValue]
    let invokedAs: String
    let workContextQuery: WorkContextQuery?
    let excludingRunID: String?
    let scope: String
    let wholeSession: Bool
    let query: String
    let offset: Int
    let exactMode: Bool
    let continuityMode: Bool
    let roleFilter: String?
    let authorFilter: String?
    let attributionFilter: SearchChatHistoryArgs.AttributionFilter?
    let sessionFilter: String?
    let currentSessionId: String?
    let sessionMeta: [String: ChatHistorySessionMetadata]
    let index: ChatHistoryIndex
    let tokens: [String]
    let normalizedQuery: String
    let before: Date?
    let after: Date?
    let dayDigest: Bool
    let limit: Int
    let sort: String
    var unreadableSessions: Set<String> = []
    var malformedRows: Set<String> = []
    var undatedMatches: Set<String> = []
    var listingFailed = false
    var scopeResolutionFailed = false
    var archived: [String: [URL]] = [:]

    init(input: [String: JSONValue], invokedAs: String, workContextQuery: WorkContextQuery?, excludingRunID: String?, scope: String,
        wholeSession: Bool, query: String, offset: Int, exactMode: Bool, continuityMode: Bool, roleFilter: String?, authorFilter: String?,
        attributionFilter: SearchChatHistoryArgs.AttributionFilter?,
        sessionFilter: String?, currentSessionId: String?, sessionMeta: [String: ChatHistorySessionMetadata], index: ChatHistoryIndex,
        tokens: [String], normalizedQuery: String, before: Date?, after: Date?, dayDigest: Bool, limit: Int, sort: String) {
        self.input = input; self.invokedAs = invokedAs; self.workContextQuery = workContextQuery; self.excludingRunID = excludingRunID
        self.scope = scope; self.wholeSession = wholeSession; self.query = query; self.offset = offset; self.exactMode = exactMode
        self.continuityMode = continuityMode; self.roleFilter = roleFilter; self.authorFilter = authorFilter; self.sessionFilter = sessionFilter
        self.attributionFilter = attributionFilter
        self.currentSessionId = currentSessionId; self.sessionMeta = sessionMeta; self.index = index; self.tokens = tokens
        self.normalizedQuery = normalizedQuery; self.before = before; self.after = after; self.dayDigest = dayDigest; self.limit = limit
        self.sort = sort
    }
}


extension ToolDispatcher {
    func impl_search_chat_history(
        input: SearchChatHistoryArgs, invokedAs: String, turn: Turn,
        searchHits: SessionHistoryReader.SearchHits? = nil,
        workContextQuery: WorkContextQuery? = nil,
        excludingRunID: String? = nil
    ) async throws -> JSONValue {
        let restricted = turn.untrustedSteering
        let ownSession = restricted ? try chatHistoryServingSession(turn) : nil
        let call = try chatHistorySearchCall(input: input, invokedAs: invokedAs, workContextQuery: workContextQuery,
            excludingRunID: excludingRunID, ownSession: ownSession)
        let (selected, phase, resolvedPreviousSessionId) = try chatHistorySelect(call)
        let searchedSessions = selected.sessions
        let ranked = chatHistoryPage(call, selected: selected)
        let trust = chatHistoryTrust(call, page: ranked.page, digestSessions: ranked.digestSessions)
        let basis = call.dayDigest ? [:] : try await chatHistoryBasis(for: ranked.page, searchHits: searchHits)
        lazy var names = ChatTranscriptEvidenceRendering.contactNames(dataRoot: dataRoot)
        let out = try ranked.page.map { hit in
            try chatHistoryHit(call, hit, digestSessions: ranked.digestSessions, trust: trust, basis: basis[hit.file] ?? [:], names: names)
        }
        return chatHistoryResponse(call, phase: phase, searchedSessions: searchedSessions, hits: ranked.hits, out: out,
            selectableCount: ranked.selectableCount, resolvedPreviousSessionId: resolvedPreviousSessionId)
    }

    private func chatHistorySearchCall(input: SearchChatHistoryArgs, invokedAs: String, workContextQuery: WorkContextQuery?,
        excludingRunID: String?, ownSession: String?) throws -> ChatHistorySearchCall {
        func given(_ value: String?) -> String? {
            value?.isEmpty == false ? value : nil
        }
        let requestedScope = (given(input.scope) ?? "all_sessions")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let scope: String = try {
            switch requestedScope {
            case "current_session", "previous_session", "all_sessions":
                return requestedScope
            default:
                throw AutonomyGateError.toolDenied(reason: "Chat history scope must be all_sessions, current_session, or previous_session.")
            }
        }()
        let wholeSession = scope == "previous_session"
        let requestedSort: String = given(input.sort).map { sort in ReadOrder(sort).map { $0 == .newest ? "newest" : "oldest" } ?? sort } ?? "relevance"
        let window = wholeSession || input.attributionFilter != nil || ["newest", "oldest"].contains(requestedSort)
            || [input.sessionID, input.after, input.before, input.since].contains {
            !($0 ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        }
        guard let rawQuery = given(input.query) ?? (window ? "" : nil) else {
            throw AutonomyGateError.toolDenied(reason: "ToolDispatcher: missing or non-string 'query'")
        }
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty || window else {
            throw AutonomyGateError.toolDenied(reason: "ToolDispatcher: empty chat-history search query")
        }
        let requestedLimit = input.limit?.wire.exactIntegerValue ?? 8
        let offset = max(0, input.offset?.wire.exactIntegerValue ?? 0)
        let mode = (given(input.mode) ?? "hybrid")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let exactMode = mode == "exact"
        let continuityMode = mode == "continuity"
        let requestedRole = given(input.role)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let roleFilter = requestedRole == Self.ownerAuthor ? "user" : requestedRole
        let authorFilter = requestedRole == Self.ownerAuthor ? Self.ownerAuthor : given(input.author)?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let requestedSession = given(input.sessionID)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let ownSession, wholeSession || (given(requestedSession).map { $0 != ownSession } == true) {
            throw Self.chatHistoryPrivacyRefusal
        }
        let sessionFilter = ownSession ?? requestedSession
        let currentSessionId = ownSession ?? given(input.currentSessionID)?.trimmingCharacters(in: .whitespacesAndNewlines)

        let sessionMeta = try readChatHistorySessionMetadata()
        let index = ChatHistoryIndex.shared(dataRoot: dataRoot)
        let normalizedQuery = query.lowercased()
        let tokens = chatSearchTokens(normalizedQuery)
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
            let day = ISO8601DateFormatter()
            day.formatOptions = [.withFullDate]
            day.timeZone = .current
            guard let date = NativeTimestampFormat.parseISO8601FractionalFirst(text) ?? day.date(from: text) else {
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
        let oneConversation = wholeSession || scope == "current_session" || !(sessionFilter ?? "").isEmpty
        let dayDigest = query.isEmpty && dated && !oneConversation && (roleFilter ?? "").isEmpty
            && (authorFilter ?? "").isEmpty && input.attributionFilter == nil
        let limit = max(1, min(requestedLimit, dayDigest ? 8 : (continuityMode ? 4 : 12)))
        guard ["relevance", "oldest", "newest"].contains(requestedSort) else {
            throw AutonomyGateError.toolDenied(reason: "Chat history sort must be relevance, oldest, newest, or another spelling of oldest or newest first.")
        }
        let chronological = query.isEmpty && (dated || input.attributionFilter != nil)
        let sort = chronological && requestedSort == "relevance" ? "newest" : requestedSort
        let call = ChatHistorySearchCall(input: continuation, invokedAs: invokedAs, workContextQuery: workContextQuery, excludingRunID: excludingRunID,
            scope: scope, wholeSession: wholeSession, query: query, offset: offset, exactMode: exactMode, continuityMode: continuityMode,
            roleFilter: roleFilter, authorFilter: authorFilter, attributionFilter: input.attributionFilter,
            sessionFilter: sessionFilter, currentSessionId: currentSessionId,
            sessionMeta: sessionMeta, index: index, tokens: tokens, normalizedQuery: normalizedQuery, before: before, after: after,
            dayDigest: dayDigest, limit: limit, sort: sort)
        do { call.archived = try ChatSessionRetention.archivedTranscripts(dataRoot: dataRoot) }
        catch { call.listingFailed = true }
        return call
    }

    private func chatHistorySelect(_ call: ChatHistorySearchCall) throws
        -> (selected: (hits: [ChatHistorySearchHit], sessions: Set<String>), phase: String, resolvedPreviousSessionId: String?) {
        let sessionFilter = call.sessionFilter, wholeSession = call.wholeSession, currentSessionId = call.currentSessionId, scope = call.scope
        func scan(_ messageFiles: [(String, URL)]) -> (hits: [ChatHistorySearchHit], sessions: Set<String>) { chatHistoryScan(call, messageFiles) }
        func allFiles() -> [(String, URL)] {
            do {
                return try ChatSessionRetention.transcriptFiles(dataRoot: dataRoot, archived: call.archived)
            } catch {
                call.listingFailed = true
                return []
            }
        }

        func files(forSessionId sessionId: String) throws -> [(String, URL)] {
            try ChatSessionRetention.transcriptFiles(
                dataRoot: dataRoot, sessionId: validatedChatSessionId(sessionId), archived: call.archived)
        }

        let selected: (hits: [ChatHistorySearchHit], sessions: Set<String>)
        let phase: String
        var resolvedPreviousSessionId: String? = nil
        if let sessionFilter, !sessionFilter.isEmpty {
            selected = scan(try files(forSessionId: sessionFilter))
            phase = "explicit_session"
        } else if wholeSession {
            if let currentSessionId, !currentSessionId.isEmpty,
               let prior = try PriorChatSession.latest(
                   excluding: currentSessionId, dataRoot: dataRoot
               ),
               try PriorChatSession.sameParticipant(
                   sessionId: currentSessionId, otherSessionId: prior.id, dataRoot: dataRoot
               ) {
                selected = scan(try files(forSessionId: prior.id))
                resolvedPreviousSessionId = prior.id
                phase = "previous_session"
            } else {
                selected = ([], [])
                phase = "previous_session_unavailable"
                call.scopeResolutionFailed = true
            }
        } else if scope == "current_session" {
            if let currentSessionId, !currentSessionId.isEmpty {
                selected = scan(try files(forSessionId: currentSessionId))
                phase = "current_session"
            } else {
                selected = ([], [])
                phase = "current_session_unavailable"
                call.scopeResolutionFailed = true
            }
        } else {
            selected = scan(allFiles())
            phase = "all_sessions"
        }
        return (selected, phase, resolvedPreviousSessionId)
    }

    private func chatHistoryScan(_ call: ChatHistorySearchCall, _ messageFiles: [(String, URL)])
        -> (hits: [ChatHistorySearchHit], sessions: Set<String>) {
        let index = call.index, roleFilter = call.roleFilter, sessionMeta = call.sessionMeta, excludingRunID = call.excludingRunID
        let workContextQuery = call.workContextQuery, authorFilter = call.authorFilter, before = call.before, after = call.after
        let normalizedQuery = call.normalizedQuery, tokens = call.tokens, exactMode = call.exactMode, query = call.query
        let continuityMode = call.continuityMode, dayDigest = call.dayDigest
        var hits: [ChatHistorySearchHit] = []
        var searchedSessions: Set<String> = []
        let fileCounts = messageFiles.reduce(into: [String: Int]()) { $0[$1.0, default: 0] += 1 }
        var firstFile: [String: Int] = [:]
        for (fileIndex, (sessionId, file)) in messageFiles.enumerated() {
            searchedSessions.insert(sessionId)
            guard let rows = try? index.rows(at: file, receipts: roleFilter == "tool") else {
                call.unreadableSessions.insert(sessionId)
                continue
            }
            let spansFiles = fileCounts[sessionId, default: 0] > 1
            let meta = sessionMeta[sessionId]
            let titleSuffix = " " + (meta?.title.map(BridgeRoutingPrefix.stripping)?.lowercased() ?? "")
            let firstHit = hits.count
            var runTools: [String: Set<String>] = [:]
            for (messageIndex, row) in rows.enumerated() {
                if !row.valid, row.identity.isEmpty { continue }
                guard row.valid, row.shape == 2 else {
                    call.malformedRows.insert("\(sessionId):\(messageIndex)")
                    continue
                }
                if spansFiles {
                    let key = sessionId + ":" + row.identity
                    if let first = firstFile[key] {
                        if first != fileIndex { continue }
                    } else { firstFile[key] = fileIndex }
                }
                if let excludingRunID, row.runId == excludingRunID { continue }
                let role = (row.role ?? "unknown").lowercased()
                if workContextQuery != nil, role == "tool",
                   let runID = row.runId, !runID.isEmpty {
                    if let tool = row.tool { runTools[runID, default: []].insert(tool) }
                }
                if let roleFilter, !roleFilter.isEmpty, role != roleFilter {
                    continue
                }
                let author = row.author
                if let authorFilter, !authorFilter.isEmpty, author?.lowercased() != authorFilter { continue }
                if role == "tool", roleFilter != "tool" { continue }
                if call.attributionFilter?.matches(row.attribution) == false { continue }
                let content = row.content
                guard !content.isEmpty else { continue }
                let instant = row.instant
                if let instant {
                    if let before, instant >= before { continue }
                    if let after, instant <= after { continue }
                }
                let searchable = row.searchable
                let workScore = workContextQuery.map { $0.score(searchable) }
                if let workScore, workScore == 0 { continue }
                let score = workScore.map(Double.init) ?? chatHistoryScore(
                    content: searchable,
                    titleSuffix: titleSuffix,
                    query: normalizedQuery,
                    tokens: tokens,
                    exactMode: exactMode
                )
                guard score > 0 || query.isEmpty else { continue }
                if (before != nil || after != nil), instant == nil {
                    call.undatedMatches.insert("\(sessionId):\(messageIndex)")
                    continue
                }
                hits.append(ChatHistorySearchHit(
                    score: score,
                    runId: row.runId,
                    sessionId: sessionId,
                    file: file,
                    sessionTitle: meta?.title,
                    sessionCreatedAt: meta?.createdAt,
                    role: role,
                    author: author,
                    authorRoute: row.route,
                    timestamp: row.timestamp ?? "",
                    timestampInstant: instant,
                    messageId: row.messageId,
                    messageIndex: messageIndex,
                    row: row,
                    neighbors: continuityMode && !dayDigest
                        ? Array(rows[max(0, messageIndex - 2)...min(rows.count - 1, messageIndex + 2)]) : [],
                    peer: row.peer
                ))
            }
            if workContextQuery != nil {
                for index in firstHit..<hits.count {
                    let tools = hits[index].runId.flatMap { runTools[$0] } ?? []
                    hits[index].workContextRank = Self.workContextActivityRank(tools)
                }
            }
        }
        return (hits, searchedSessions)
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
        let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
        let pattern = "\\b(today|yesterday|last\\s+night|[0-9]{4}-[0-9]{2}-[0-9]{2}|(?:\(months.joined(separator: "|")))\\s+[0-9]{1,2}(?:,?\\s+[0-9]{4})?)\\b"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        let matches = regex.matches(in: query, range: NSRange(query.startIndex..., in: query))
        guard !matches.isEmpty else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let today = calendar.startOfDay(for: Date())
        var days: Set<Date> = []
        for match in matches {
            guard let range = Range(match.range, in: query) else { return [] }
            let text = query[range].lowercased()
            let parts = text.split { $0.isWhitespace || $0 == "," || $0 == "-" }.map(String.init)
            if text == "today" { days.insert(today); continue }
            if text == "yesterday" || parts == ["last", "night"] {
                guard let date = calendar.date(byAdding: .day, value: -1, to: today) else { return [] }
                days.insert(date)
                continue
            }
            let year: Int?
            let month: Int?
            let day: Int?
            if let index = months.firstIndex(of: parts[0]) {
                year = parts.count == 3 ? Int(parts[2]) : calendar.component(.year, from: today)
                month = index + 1
                day = Int(parts[1])
            } else {
                year = Int(parts[0]); month = Int(parts[1]); day = Int(parts[2])
            }
            guard let year, let month, let day,
                  let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
                  calendar.dateComponents([.year, .month, .day], from: date) == DateComponents(year: year, month: month, day: day)
            else { return [] }
            days.insert(date)
        }
        return days
    }

    private func chatSearchTokens(_ normalizedQuery: String) -> [String] {
        let stopWords: Set<String> = [
            "the", "and", "for", "with", "that", "this", "from", "into",
            "about", "what", "when", "where", "who", "why", "how",
        ]
        let pieces = normalizedQuery.components(separatedBy: CharacterSet.alphanumerics.inverted)
        var seen: Set<String> = []
        var out: [String] = []
        for piece in pieces {
            guard piece.count >= 2, !stopWords.contains(piece), seen.insert(piece).inserted else {
                continue
            }
            out.append(piece)
        }
        return out
    }

    private func chatHistoryScore(
        content: String,
        titleSuffix: String,
        query: String,
        tokens: [String],
        exactMode: Bool
    ) -> Double {
        var searchable = content.lowercased()
        searchable.append(titleSuffix)
        let phraseMatch = searchable.contains(query)
        if exactMode {
            return phraseMatch ? 1.0 : 0.0
        }
        var score = phraseMatch ? 1.0 : 0.0
        if !tokens.isEmpty {
            let matched = tokens.count { searchable.contains($0) }
            score += Double(matched) / Double(tokens.count)
        }
        return score
    }

    func chatHistoryPreview(content: String, query: String, tokens: [String]) -> String {
        let maxChars = 360
        let compact = content.replacingOccurrences(
            of: "\\s+",
            with: " ",
            options: .regularExpression
        )
        guard compact.prefix(maxChars).endIndex != compact.endIndex else { return compact }
        let range = compact.range(of: query, options: [.caseInsensitive, .diacriticInsensitive])
            ?? tokens.lazy.compactMap { compact.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) }.first
        let anchorOffset = range.map { compact.distance(from: compact.startIndex, to: $0.lowerBound) } ?? 0
        let startOffset = max(0, anchorOffset - 90)
        let start = compact.index(compact.startIndex, offsetBy: startOffset)
        let end = compact.index(start, offsetBy: maxChars, limitedBy: compact.endIndex) ?? compact.endIndex
        var snippet = String(compact[start..<end])
        if startOffset > 0 { snippet = "... " + snippet }
        if end < compact.endIndex { snippet += " ..." }
        return snippet
    }
}
