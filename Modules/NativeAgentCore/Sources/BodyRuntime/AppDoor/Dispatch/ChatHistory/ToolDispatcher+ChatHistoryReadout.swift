import DeskCore
import MindCore
import GRDB
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `ToolDispatcher+ChatHistoryReadout.swift` | Page transcript hits with trust and coverage |

extension ToolDispatcher {
    func chatHistoryPage(_ call: ChatHistorySearchCall, hits: inout [ChatHistorySearchHit], sessions: Set<String>) -> ChatHistoryFound {
        let sort = call.sort, dayDigest = call.dayDigest, workContextQuery = call.workContextQuery, offset = call.offset, limit = call.limit
        func hitsOrder(_ lhs: ChatHistorySearchHit, _ rhs: ChatHistorySearchHit) -> Bool {
            if sort == "relevance", lhs.score != rhs.score { return lhs.score > rhs.score }
            switch (lhs.line.instant, rhs.line.instant) {
            case let (left?, right?) where left != right: return sort == "oldest" ? left < right : left > right
            case (_?, nil): return true
            case (nil, _?): return false
            default: break
            }
            if lhs.sessionId != rhs.sessionId { return lhs.sessionId < rhs.sessionId }
            return sort == "oldest" ? lhs.messageIndex < rhs.messageIndex : lhs.messageIndex > rhs.messageIndex
        }
        let byWork = workContextQuery != nil && !dayDigest
        let newest = byWork && limit > 1 ? hits.min(by: hitsOrder) : nil
        hits.sort {
            if byWork, $0.workContextRank != $1.workContextRank { return $0.workContextRank < $1.workContextRank }
            return hitsOrder($0, $1)
        }
        let days = dayDigest ? Dictionary(grouping: hits, by: \.sessionId) : [:]
        let page: [ChatHistorySearchHit]
        let selectableCount: Int
        var titles: [ConversationDigest] = []
        if dayDigest {
            var seen: Set<String> = []
            let sessions = hits.filter { seen.insert($0.sessionId).inserted }
            selectableCount = sessions.count
            page = Array(sessions.dropFirst(min(offset, sessions.count)).prefix(limit))
        } else if workContextQuery != nil {
            var chosen: [ChatHistorySearchHit] = []
            var represented: Set<String> = []
            func append(_ hit: ChatHistorySearchHit) {
                let identity = hit.sessionId + ":" + (hit.line.runId.flatMap { $0.isEmpty ? nil : $0 }
                    ?? "row:\(hit.messageIndex)")
                if represented.insert(identity).inserted { chosen.append(hit) }
            }
            if let first = hits.first { append(first) }
            if let newest { append(newest) }
            for hit in hits.dropFirst() { append(hit) }
            selectableCount = chosen.count
            page = Array(chosen.dropFirst(min(offset, chosen.count)).prefix(limit))
        } else {
            selectableCount = hits.count + call.titles.count
            page = Array(hits.dropFirst(min(offset, hits.count)).prefix(limit))
            titles = Array(call.titles.dropFirst(max(0, offset - hits.count)).prefix(limit - page.count))
        }
        return ChatHistoryFound(sessions: sessions, hitCount: hits.count, selectableCount: selectableCount, titles: titles, page: page, days: days)
    }

    func chatHistoryShown(_ call: ChatHistorySearchCall, _ page: ArraySlice<ChatHistorySearchHit>, days: [String: [ChatHistorySearchHit]],
                          in picture: HistoryPicture) throws -> [ChatHistoryShownHit] {
        let linked = call.linked
        let receipts = call.roleFilter == "tool"
        let files = Set(page.map(\.file))
        var links: [URL: HistoryExchange] = [:], positions: [URL: [Int: Int]] = [:]
        if linked {
            for file in files {
                guard let manifest = picture.read[file] else { continue }
                links[file] = HistoryExchange(manifest)
                if call.continuityMode {
                    positions[file] = Dictionary(manifest.lines.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
                }
            }
        }
        var tools: [Int: SaidLines.Line] = [:]
        if linked, !receipts, call.roleFilter?.isEmpty != false, call.authorFilter?.isEmpty != false {
            let numbers = Set(page.flatMap { links[$0.file]?[$0.line.number]?.lines ?? [] }.filter { picture.said.place(of: $0) == nil })
            for line in try picture.reading({ try SaidLines.linked(numbers, in: $0) }) {
                guard line.isMessage, chatHistoryAsks(call, line),
                      line.instant != nil || (call.before == nil && call.after == nil) else { continue }
                tools[line.number] = line
            }
        }
        func header(_ number: Int) -> SaidLines.Line? {
            picture.said.place(of: number).map { picture.said.lines[$0] } ?? tools[number]
        }
        let selected = page.map { hit in
            let number = hit.line.number, eligible = call.eligible[hit.file] ?? []
            let group = links[hit.file]?[number]
            func allowed(_ other: Int) -> Bool {
                guard other != number, eligible.contains(other) || tools[other] != nil,
                      let line = header(other), line.peer == nil || line.peer == hit.line.peer else { return false }
                return ["assistant", "user", "tool"].contains(line.role)
            }
            let members = group?.lines.filter(allowed) ?? []
            var adjacent: [Int] = []
            if call.continuityMode, !receipts, let link = links[hit.file] {
                adjacent = link.adjacent(to: number) { other in
                    eligible.contains(other) && allowed(other) && header(other)?.hasWords == true
                }
            }
            let own = Array((days[hit.sessionId] ?? []).lazy.filter(call.isOwners).prefix(6))
            return (hit: hit, group: group, members: members, adjacent: adjacent, own: own)
        }
        var needed = Set<Int>()
        for entry in selected {
            needed.insert(entry.hit.line.number)
            needed.formUnion(entry.members)
            needed.formUnion(entry.adjacent)
            needed.formUnion(entry.own.map(\.line.number))
        }
        let rows = try picture.rows(Array(needed), receipts: receipts).mapValues { saved in
            var row = saved
            row.author = call.author(saved.author)
            return row
        }
        return selected.compactMap { entry in
            let hit = entry.hit
            guard let row = rows[hit.line.number] else { return nil }
            let near = entry.adjacent.compactMap { number -> (index: Int, row: ChatHistorySearchRow)? in
                guard let index = positions[hit.file]?[number], let row = rows[number] else { return nil }
                return (index, row)
            }
            let incomplete = entry.group?.incomplete == true && (entry.group?.answer == nil
                || entry.group?.answer == hit.line.number || entry.group?.answer.map(entry.members.contains) == true)
            return ChatHistoryShownHit(hit: hit, row: row, exchange: entry.members.compactMap { rows[$0] },
                answer: entry.group?.answer.flatMap { rows[$0]?.messageId }, incomplete: incomplete ? true : nil,
                neighbors: near, day: days[hit.sessionId] ?? [],
                own: entry.own.compactMap { message in rows[message.line.number].map { (hit: message, row: $0) } })
        }
    }

    func chatHistoryTrust(_ call: ChatHistorySearchCall, page: [ChatHistoryShownHit]) -> PeerDataTaint.TrustRead {
        var peers: [String] = []
        for shown in page {
            let rows = call.dayDigest ? shown.own.map(\.row) : [shown.row] + shown.neighbors.map(\.row) + shown.exchange
            for row in rows { peers += Self.historyPeerPrincipals(row.peer) }
        }
        return PeerTrust.read(peers, dataRoot: dataRoot)
    }

    private func chatHistoryWords(_ call: ChatHistorySearchCall, _ row: ChatHistorySearchRow, role: String, passage: Int? = nil) -> String {
        let budget = 368
        if !call.dayDigest, call.workContextQuery == nil, role != "tool", row.displayPrefix.isEmpty,
           !row.searchable.isEmpty, row.searchable.prefix(budget - 8).endIndex == row.searchable.endIndex {
            return row.searchable
        }
        let words = chatHistoryPreview(content: row.searchable.isEmpty ? row.content : row.searchable,
                                       query: call.query, tokens: call.tokens, passage: passage, maxChars: max(1, budget - 8 - row.displayPrefix.count))
        let plain = role == "tool" ? words.replacing(/\\+(["\/])/) { $0.output.1 }.replacing(/\\+[nrt]/, with: " ") : words
        return String((row.displayPrefix + plain).prefix(budget))
    }

    private func replyQuotes(_ reply: ChatHistorySearchRow?) -> [String]? {
        guard let reply, reply.role == "assistant", reply.searchable.contains(">") else { return nil }
        let text = TranscriptGrouping.readableText(ChatSecretRedactor.redactText(reply.searchable))
        let pieces = TranscriptDocument.replyPieces(text, ink: .primary, edge: false)
        let quotes = pieces.compactMap { $0.kind.quotedText }.map(ChatSecretRedactor.redactText)
        return quotes.isEmpty ? nil : quotes
    }

    private func includeExchange(_ shown: ChatHistoryShownHit, in message: inout SavedMessage, call: ChatHistorySearchCall,
                                 turn: Turn, trust: PeerDataTaint.TrustRead) {
        guard call.linked else { return }
        let row = shown.row
        let request = shown.exchange.first { $0.role == "user" }
        let answer = shown.exchange.first { $0.messageId == shown.answer }
        let endpoints: [ChatHistorySearchRow?] = [answer, row, request]
        let ordered = endpoints.compactMap { $0 } + shown.exchange.reversed().filter(\.isToolRow)
        let source = ordered.lazy.compactMap { source -> (ChatHistorySearchRow, ArtifactContext.File)? in
            ArtifactContext.files(source, dataRoot: self.dataRoot, turn: turn).first.map { (source, $0) }
        }.first
        let work = shown.exchange.last { $0.act != nil }
        let paired = row.role == "user" ? answer : request
        let reply = row.role == "user" ? answer : row
        let quotes = call.mode == "quotes" ? replyQuotes(reply) : nil
        guard source != nil || paired != nil || work != nil || shown.incomplete == true || quotes != nil else { return }
        let evidence = source?.0 ?? work
        let whose = row.whose + (evidence?.messageId == row.messageId ? [] : evidence?.whose ?? []) + (paired?.whose ?? [])
        message.hear(Self.heardFrom(row.peer, whose: whose, words: message.text ?? message.preview ?? "", dataRoot: dataRoot, trust: trust))
        var context = ExchangeContext(incomplete: shown.incomplete)
        if let quotes {
            context.replyQuotes = quotes
            context.replyMessageID = reply?.messageId
            if row.role == "user" { context.replyAt = reply?.timestamp }
        }
        if let (_, file) = source {
            context.file = String(file.name.prefix(80))
            context.openCurrentFile = file.opener
        } else { context.act = work?.act }
        if let paired, quotes == nil || paired.role == "user" || !paired.displayPrefix.isEmpty {
            let excerpt = ArtifactContext.safeText(paired.displayPrefix + paired.searchable, cap: 128)
            if !excerpt.isEmpty {
                if paired.role == "user" { context.request = excerpt } else { context.answer = excerpt }
            }
        }
        message.exchange = context
    }

    func chatHistoryDigest(_ call: ChatHistorySearchCall, _ shown: ChatHistoryShownHit, trust: PeerDataTaint.TrustRead) -> ConversationDigest {
        let dated = shown.day.compactMap { message in
            message.line.instant.map { (time: $0, stamp: message.line.timestamp ?? "") }
        }
        let own = shown.own.map { message -> ConversationDigest.Own in
            let words = chatHistoryWords(call, message.row, role: shown.hit.line.role)
            var row = ConversationDigest.Own(messageID: message.hit.line.messageId, timestamp: message.hit.line.timestamp ?? "",
                                             preview: String(words.prefix(160)))
            row.hear(Self.heardFrom(message.row.peer, words: words, dataRoot: dataRoot, trust: trust))
            return row
        }
        return ConversationDigest(sessionID: shown.hit.sessionId, title: shown.hit.session?.title, messageCount: shown.day.count,
            firstMessageAt: dated.min { $0.time < $1.time }?.stamp, lastMessageAt: dated.max { $0.time < $1.time }?.stamp,
            ownMessageCount: shown.day.count(where: call.isOwners), ownMessages: own)
    }

    func chatHistoryHit(_ call: ChatHistorySearchCall, _ shown: ChatHistoryShownHit, trust: PeerDataTaint.TrustRead, turn: Turn,
                        names: @autoclosure () -> [String: String]) throws -> SavedMessage {
        let hit = shown.hit, row = shown.row, line = hit.line
        let words = call.full ? row.content : chatHistoryWords(call, row, role: line.role, passage: hit.passage)
        let named = line.messageId.flatMap { $0.isEmpty ? nil : $0 }
        var message = SavedMessage(messageID: named, sessionID: hit.sessionId, role: line.role, timestamp: line.timestamp ?? "",
            text: call.full ? words : nil, preview: call.full ? nil : words,
            sessionTitle: hit.session?.title.flatMap { $0.isEmpty ? nil : $0 },
            author: row.author, authorRoute: row.author == nil ? nil : row.route ?? "unknown",
            score: call.query.isEmpty ? nil : hit.score,
            sessionCreatedAt: hit.session?.createdAt.flatMap { $0.isEmpty ? nil : $0 },
            evidenceType: line.role == "tool" ? "persisted_tool_receipt" : nil)
        let whose = row.whose
        message.hear(Self.heardFrom(row.peer, whose: whose, words: words, dataRoot: dataRoot, trust: trust))
        if call.workContextQuery == nil, !words.isEmpty, let attribution = row.attribution {
            message.attribution = try ChatTranscriptEvidenceRendering.shownAttribution(attribution, names: names())
        }
        if call.workContextQuery != nil {
            message.messageIndex = hit.messageIndex
            message.readLocator = named.map { DoorRead.message($0, session: hit.sessionId) }
            message.rankingBasis = [
                "same_turn_tool_activity_without_history_lookup",
                "no_classifiable_turn_activity",
                "turn_includes_history_lookup"
            ][hit.workContextRank]
        } else if call.full {
            if !row.displayPrefix.isEmpty { message.note = row.displayPrefix }
        } else if let raw = row.rawContent, words.utf8.elementsEqual(raw.utf8) {
            message.previewIsText = true
        }
        if line.role == "assistant" { message.base(on: row.basis(dataRoot), includeTurn: call.full) }
        if call.continuityMode {
            message.surroundingMessages = shown.neighbors.map { index, near in
                let content = near.displayPrefix + near.searchable
                let basis = near.role == "assistant" ? near.basis(dataRoot) : nil
                var value = NearbyMessage(messageID: near.messageId, role: near.role ?? "unknown", timestamp: near.timestamp,
                    preview: String(content.prefix(240)), truncated: content.count > 240, messageIndex: index,
                    author: near.author, authorRoute: near.author == nil ? nil : near.route ?? "unknown",
                    basedOn: basis?.outcomes, basedOnUnread: basis?.isUnread == true ? true : nil,
                    readLocator: near.messageId.map { DoorRead.message($0, session: hit.sessionId) })
                value.hear(Self.heardFrom(near.peer, words: content, dataRoot: dataRoot, trust: trust))
                return value
            }
        }
        includeExchange(shown, in: &message, call: call, turn: turn, trust: trust)
        return message
    }

    func chatHistoryResponse(_ call: ChatHistorySearchCall, phase: String, found: ChatHistoryFound, hits: [SavedMessage],
        digests: [ConversationDigest], taken: Int, resolvedPreviousSessionId: String?) -> ChatSearch {
        let input = call.input, query = call.query, before = call.before, after = call.after
        let unread = call.scopeResolutionFailed || call.listingFailed || !call.unreadableSessions.isEmpty || !call.malformedRows.isEmpty
            || !call.undatedMatches.isEmpty
        var response = ChatSearch(hits: hits, conversations: call.dayDigest || !digests.isEmpty ? digests : nil, hitCount: found.hitCount,
            returnedCount: call.dayDigest ? digests.count : hits.count, hasMore: call.offset + taken < found.selectableCount, offset: call.offset, query: query,
            mode: call.dayDigest ? "day_digest" : call.mode,
            scope: call.scope, phase: phase, sort: call.sort, searchedSessionCount: found.sessions.count,
            coverage: HistoryCoverage(complete: !unread, scope: phase, scopeResolutionFailed: call.scopeResolutionFailed,
                directoryListingFailed: call.listingFailed, unreadableSessionCount: call.unreadableSessions.count,
                malformedRowCount: call.malformedRows.count, undatedMatchesExcluded: call.undatedMatches.count))
        if call.roleFilter == "tool" {
            (response.evidenceType, response.receiptCoverage) = ("persisted_tool_receipt", Self.toolReceiptCoverage)
        }
        if call.workContextQuery != nil {
            response.selectionPolicy = """
                Prefer matching turns with recorded activity outside history lookup, newest within each tier; retain the newest matching context \
                and one excerpt per known run. Action activity is a retrieval hint, not proof of success. Ordinary history search remains \
                available for every matching row.
                """
        }
        if before != nil { response.before = input["before"]?.stringValue }
        if after != nil { response.after = input["after"]?.stringValue }
        if !query.isEmpty, before == nil, after == nil, let days = Self.chatHistoryQueryDays(query) {
            response.dateQueryNote = """
                Dates in query text do not filter results. Use after and before to search a local day. A month/day without a year \
                is read as the last one that passed.
                """
            if days.count == 1, let day = days.first,
               let nextDay = Calendar.current.date(byAdding: .day, value: 1, to: day) {
                let formatter = DateFormatter()
                formatter.calendar = Calendar(identifier: .gregorian)
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = .current
                formatter.dateFormat = "yyyy-MM-dd"
                var args = input.filter {
                    ["scope", "full", "session_id", "current_session_id", "role", "author", "speaker", "relay", "attribution", "limit"].contains($0.key)
                }
                if call.mode == "quotes" { args["mode"] = .string("quotes") }
                args["after"] = .string(formatter.string(from: day))
                args["before"] = .string(formatter.string(from: nextDay))
                response.nextCall = DoorCall("chat.search", args)
            }
        }
        if let author = call.authorFilter, !author.isEmpty { response.author = author }
        if call.sort != "relevance", !call.exactMode, !query.isEmpty {
            response.searchHint = "Partial matches included. Use exact for the whole phrase."
        }
        if unread {
            response.coverageNote = """
                Some evidence could not be searched or dated. Missing results do not establish absence; coverage applies only to the reported \
                search scope.
                """
        }
        if response.hasMore {
            let next = call.offset + taken
            response.nextOffset = next
            var args = input.filter { !$0.key.hasPrefix("__") && $0.key != "current_session_id" }
            args["offset"] = .int(Int64(next))
            response.nextCall = DoorCall("chat.search", args)
        }
        if let current = call.currentSessionId, !current.isEmpty { response.currentSessionID = current }
        response.previousSessionID = resolvedPreviousSessionId
        return response
    }
}

extension ToolDispatcher {
    static func historyPeerPrincipals(_ peer: String?) -> [String] {
        (peer ?? "").split(separator: "\n").map(String.init)
    }

    static func heardFrom(_ peer: String?, whose: [String] = [], words: String, dataRoot: URL,
                          trust: PeerDataTaint.TrustRead? = nil) -> HeardFrom {
        var heard = HeardFrom()
        if !whose.isEmpty, !words.isEmpty { heard.whose = WhoseWords.shown(whose) }
        let principals = historyPeerPrincipals(peer)
        guard let speaker = principals.first else { return heard }
        let trust = trust ?? PeerTrust.read(principals, dataRoot: dataRoot)
        let attested = principals.map { trust.principal($0) }
        heard.agent = speaker
        heard.untrustedRemoteData = !attested.allSatisfy { trust.ownerTrusts($0) } && !words.isEmpty
        if attested[0] != speaker { heard.agentID = attested[0] }
        if principals.count > 1 { heard.steeredBy = Array(principals.dropFirst()) }
        return heard
    }
}
