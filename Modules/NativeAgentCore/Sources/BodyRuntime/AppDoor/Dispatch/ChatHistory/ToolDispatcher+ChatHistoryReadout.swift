import MindCore
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `ToolDispatcher+ChatHistoryReadout.swift` | Page transcript hits with trust and coverage |

extension ToolDispatcher {
    func chatHistoryPage(_ call: ChatHistorySearchCall, selected: (hits: [ChatHistorySearchHit], sessions: Set<String>))
        -> (hits: [ChatHistorySearchHit], digestSessions: [String: [ChatHistorySearchHit]], page: [ChatHistorySearchHit], selectableCount: Int) {
        let sort = call.sort, dayDigest = call.dayDigest, workContextQuery = call.workContextQuery, offset = call.offset, limit = call.limit
        var hits = selected.hits
        func hitsOrder(_ lhs: ChatHistorySearchHit, _ rhs: ChatHistorySearchHit) -> Bool {
            if sort == "relevance", lhs.score != rhs.score { return lhs.score > rhs.score }
            switch (lhs.timestampInstant, rhs.timestampInstant) {
            case let (left?, right?) where left != right: return sort == "oldest" ? left < right : left > right
            case (_?, nil): return true
            case (nil, _?): return false
            default: break
            }
            if lhs.sessionId != rhs.sessionId { return lhs.sessionId < rhs.sessionId }
            return sort == "oldest" ? lhs.messageIndex < rhs.messageIndex : lhs.messageIndex > rhs.messageIndex
        }
        hits.sort(by: hitsOrder)
        let digestSessions = dayDigest ? Dictionary(grouping: hits, by: \.sessionId) : [:]
        let page: [ChatHistorySearchHit]
        let selectableCount: Int
        if dayDigest {
            var seen: Set<String> = []
            let sessions = hits.filter { seen.insert($0.sessionId).inserted }
            selectableCount = sessions.count
            page = Array(sessions.dropFirst(min(offset, sessions.count)).prefix(limit))
        } else if workContextQuery != nil {
            let newest = hits.first
            var ranked = hits.sorted {
                if $0.workContextRank != $1.workContextRank { return $0.workContextRank < $1.workContextRank }
                return hitsOrder($0, $1)
            }
            var chosen: [ChatHistorySearchHit] = []
            var represented: Set<String> = []
            func append(_ hit: ChatHistorySearchHit) {
                let identity = hit.sessionId + ":" + (hit.runId.flatMap { $0.isEmpty ? nil : $0 }
                    ?? "row:\(hit.messageIndex)")
                if represented.insert(identity).inserted { chosen.append(hit) }
            }
            if !ranked.isEmpty { append(ranked.removeFirst()) }
            if limit > 1, let newest { append(newest) }
            for hit in ranked { append(hit) }
            selectableCount = chosen.count
            page = Array(chosen.dropFirst(min(offset, chosen.count)).prefix(limit))
        } else {
            selectableCount = hits.count
            page = Array(hits.dropFirst(min(offset, hits.count)).prefix(limit))
        }
        return (hits, digestSessions, page, selectableCount)
    }

    func chatHistoryTrust(_ call: ChatHistorySearchCall, page: [ChatHistorySearchHit],
                                  digestSessions: [String: [ChatHistorySearchHit]]) -> PeerDataTaint.TrustRead {
        var peers: [String] = []
        if call.dayDigest {
            for hit in page {
                let own = (digestSessions[hit.sessionId] ?? [])
                    .filter { $0.role == "user" && $0.author == Self.ownerAuthor }
                for message in own.prefix(6) { peers += Self.historyPeerPrincipals(message.peer) }
            }
        } else {
            for hit in page {
                peers += Self.historyPeerPrincipals(hit.peer)
                if call.continuityMode {
                    let startIndex = max(0, hit.messageIndex - 2)
                    for (localIndex, neighbor) in hit.neighbors.enumerated() {
                        guard startIndex + localIndex != hit.messageIndex,
                              let role = neighbor.role, ["user", "assistant"].contains(role),
                              call.roleFilter == nil || call.roleFilter == role,
                              neighbor.rawContent != nil,
                              call.authorFilter?.isEmpty != false || neighbor.author?.lowercased() == call.authorFilter,
                              call.excludingRunID == nil || neighbor.runId != call.excludingRunID else { continue }
                        peers += Self.historyPeerPrincipals(neighbor.peer)
                    }
                }
            }
        }
        return PeerTrust.read(peers, dataRoot: dataRoot)
    }

    func chatHistoryBasis(for page: [ChatHistorySearchHit], searchHits: SessionHistoryReader.SearchHits?) async throws -> [URL: [String: JSONValue]] {
        let reader = SessionHistoryReader(dataRoot: dataRoot)
        var byFile: [URL: [String: JSONValue]] = [:]
        var held: [String: SessionHistoryReader.SearchHits.File] = [:]
        for (file, hits) in Dictionary(grouping: page, by: \.file) {
            try Task.checkCancellation()
            guard let session = hits.first?.sessionId else { continue }
            let ids = Set(hits.flatMap { [$0.row] + $0.neighbors }.compactMap { row in
                row.role?.lowercased() == "assistant" ? row.messageId : nil
            })
            guard !ids.isEmpty else { continue }
            var basis = Dictionary(uniqueKeysWithValues: ids.map { ($0, JSONValue.null) })
            do {
                let revision = searchHits == nil ? nil : ContactThread.regularFileRevision(at: file)
                let read = try await reader.messagesWithStats(forSessionId: session, strictEvidence: true, transcriptURL: file)
                let wanted: Set<String> = revision == nil ? [] : Set(hits.compactMap(\.messageId))
                var rows: [String: (index: Int, message: HistoryChatMessage)] = [:]
                for (index, message) in read.messages.enumerated() {
                    guard let row = message.extras?.objectValue, let id = row["id"]?.stringValue else { continue }
                    if wanted.contains(id), rows[id] == nil { rows[id] = (index, message) }
                    guard ids.contains(id), message.role.lowercased() == "assistant" else { continue }
                    basis[id] = ConversationReader.basedOn(row["metadata"]?.objectValue, dataRoot: dataRoot)
                }
                if let revision, !rows.isEmpty, read.stats.mode == "full", !read.stats.truncated,
                   ContactThread.regularFileRevision(at: file) == revision {
                    held[file.path] = .init(session: session, revision: revision, stats: read.stats, rows: rows)
                }
            } catch is CancellationError { throw CancellationError() }
            catch { }
            byFile[file] = basis
        }
        searchHits?.replace(with: held)
        return byFile
    }

    func chatHistoryHit(_ call: ChatHistorySearchCall, _ hit: ChatHistorySearchHit,
                        digestSessions: [String: [ChatHistorySearchHit]], trust: PeerDataTaint.TrustRead, basis: [String: JSONValue],
                        names: @autoclosure () -> [String: String]) throws -> JSONValue {
        let query = call.query, tokens = call.tokens, dayDigest = call.dayDigest, currentSessionId = call.currentSessionId
        let workContextQuery = call.workContextQuery, continuityMode = call.continuityMode, roleFilter = call.roleFilter
        let authorFilter = call.authorFilter, excludingRunID = call.excludingRunID
        func preview(_ hit: ChatHistorySearchHit) -> String {
            String((hit.row.displayPrefix + chatHistoryPreview(
                content: hit.row.searchable.isEmpty ? hit.row.content : hit.row.searchable,
                query: query, tokens: tokens)).prefix(368))
        }
        if dayDigest {
            let messages = digestSessions[hit.sessionId] ?? []
            let dated = messages.compactMap { message in
                message.timestampInstant.map { (time: $0, stamp: message.timestamp) }
            }
            let ownMessages = messages.filter { $0.role == "user" && $0.author == Self.ownerAuthor }
            let own = ownMessages.prefix(6).map { message -> JSONValue in
                let words = preview(message)
                var row: [String: JSONValue] = [
                    "timestamp": .string(message.timestamp),
                    "preview": .string(String(words.prefix(160))),
                ]
                if let id = message.messageId { row["message_id"] = .string(id) }
                row.merge(Self.historyEvidence(message.peer, words: words, dataRoot: dataRoot, trust: trust)) { _, new in new }
                return JSONValue.object(row)
            }
            let digest: JSONValue = .object([
                "session_id": .string(hit.sessionId),
                "session_title": hit.sessionTitle.map(JSONValue.string) ?? .null,
                "message_count": .int(Int64(messages.count)),
                "first_time": dated.min { $0.time < $1.time }.map { .string($0.stamp) } ?? .null,
                "last_time": dated.max { $0.time < $1.time }.map { .string($0.stamp) } ?? .null,
                "own_message_count": .int(Int64(ownMessages.count)),
                "own_messages": .array(own),
            ])
            return digest
        }
        let words = preview(hit)
        var obj: [String: JSONValue] = [
            "session_id": .string(hit.sessionId),
            "role": .string(hit.role),
            "timestamp": .string(hit.timestamp),
            "message_index": .int(Int64(hit.messageIndex)),
            "preview": .string(words),
            "score": .double(hit.score),
        ]
        if let currentSessionId, !currentSessionId.isEmpty {
            obj["is_current_session"] = .bool(hit.sessionId == currentSessionId)
        }
        if hit.role == "tool" { obj["evidence_type"] = .string("persisted_tool_receipt") }
        if let author = hit.author {
            obj["author"] = .string(author)
            obj["author_route"] = .string(hit.authorRoute ?? "unknown")
        }
        obj.merge(Self.historyEvidence(hit.peer, words: words, dataRoot: dataRoot, trust: trust)) { _, new in new }
        if workContextQuery == nil, !words.isEmpty, let attribution = hit.row.attribution {
            obj["attribution"] = try JSONValue.fromEncodable(attribution)
            ChatTranscriptEvidenceRendering.resolveAttributionNames(in: &obj, names: names())
        }
        if workContextQuery != nil {
            obj["ranking_basis"] = .string([
                "same_turn_tool_activity_without_history_lookup",
                "no_classifiable_turn_activity",
                "turn_includes_history_lookup"
            ][hit.workContextRank])
        }
        if let title = hit.sessionTitle, !title.isEmpty { obj["session_title"] = .string(title) }
        if let created = hit.sessionCreatedAt, !created.isEmpty { obj["session_created_at"] = .string(created) }
        obj["source_path"] = .string("chat/messages/\(hit.sessionId).jsonl")
        if let messageId = hit.messageId, !messageId.isEmpty {
            if hit.role == "assistant" { obj["based_on"] = basis[messageId] }
            obj["message_id"] = .string(messageId)
            obj["read_locator"] = .object([
                "tool": .string("read_chat_message"),
                "arguments": .object(["session_id": .string(hit.sessionId), "message_id": .string(messageId)]),
            ])
        }
        if continuityMode { obj["surrounding_messages"] = .array(Self.continuityNeighbors(
            rows: hit.neighbors, startIndex: max(0, hit.messageIndex - 2), index: hit.messageIndex,
            roleFilter: roleFilter, authorFilter: authorFilter, attributionFilter: call.attributionFilter, sessionId: hit.sessionId,
            excludingRunID: excludingRunID, dataRoot: dataRoot, trust: trust, basis: basis)) }
        return .object(obj)
    }

    func chatHistoryResponse(_ call: ChatHistorySearchCall, phase: String, searchedSessions: Set<String>, hits: [ChatHistorySearchHit],
        out: [JSONValue], selectableCount: Int, resolvedPreviousSessionId: String?) -> JSONValue {
        let input = call.input, invokedAs = call.invokedAs, query = call.query, scope = call.scope, sort = call.sort, offset = call.offset
        let dayDigest = call.dayDigest, continuityMode = call.continuityMode, exactMode = call.exactMode, roleFilter = call.roleFilter
        let workContextQuery = call.workContextQuery, before = call.before, after = call.after, authorFilter = call.authorFilter
        let currentSessionId = call.currentSessionId, scopeResolutionFailed = call.scopeResolutionFailed, listingFailed = call.listingFailed
        let unreadableSessions = call.unreadableSessions, malformedRows = call.malformedRows, undatedMatches = call.undatedMatches
        var response: [String: JSONValue] = [
            "status": .string(scopeResolutionFailed ? "unavailable" : "ok"),
            "runtime": .string("swift-native"),
            "tool": .string(invokedAs),
            "source": .string("chat_history_jsonl"),
            "query": .string(query),
            "mode": .string(dayDigest ? "day_digest" : (continuityMode ? "continuity" : (exactMode ? "exact" : "hybrid"))),
            "scope": .string(scope),
            "phase": .string(phase),
            "sort": .string(sort),
            "coverage": .object([
                "complete": .bool(!scopeResolutionFailed && !listingFailed && unreadableSessions.isEmpty && malformedRows.isEmpty && undatedMatches.isEmpty),
                "scope_resolution_failed": .bool(scopeResolutionFailed),
                "directory_listing_failed": .bool(listingFailed),
                "unreadable_session_count": .int(Int64(unreadableSessions.count)),
                "malformed_row_count": .int(Int64(malformedRows.count)),
                "undated_matches_excluded": .int(Int64(undatedMatches.count)),
                "scope": .string(phase),
            ]),
            "searched_session_count": .int(Int64(searchedSessions.count)),
            "hit_count": .int(Int64(hits.count)),
            "returned_count": .int(Int64(out.count)),
            "offset": .int(Int64(offset)),
            "has_more": .bool(offset + out.count < selectableCount),
            "hits": .array(out),
        ]
        if roleFilter == "tool" {
            response["evidence_type"] = .string("persisted_tool_receipt")
            response["receipt_coverage"] = .string(Self.toolReceiptCoverage)
        }
        if workContextQuery != nil {
            response["selection_policy"] = .string("""
                Prefer matching turns with recorded activity outside history lookup, newest within each tier; retain the newest matching context \
                and one excerpt per known run. Action activity is a retrieval hint, not proof of success. Ordinary history search remains \
                available for every matching row.
                """)
        }
        if before != nil { response["before"] = input["before"] }
        if after != nil { response["after"] = input["after"] }
        if before == nil, after == nil, let days = Self.chatHistoryQueryDays(query) {
            response["date_query_note"] = .string("""
                Dates in query text do not filter results. Use after and before to search a local day. A month/day without a year \
                uses the current local year.
                """)
            if days.count == 1, let day = days.first,
               let nextDay = Calendar.current.date(byAdding: .day, value: 1, to: day) {
                let formatter = DateFormatter()
                formatter.calendar = Calendar(identifier: .gregorian)
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = .current
                formatter.dateFormat = "yyyy-MM-dd"
                var args = input.filter {
                    ["scope", "session_id", "current_session_id", "role", "author", "speaker", "relay", "attribution", "limit"].contains($0.key)
                }
                args["after"] = .string(formatter.string(from: day))
                args["before"] = .string(formatter.string(from: nextDay))
                response["next_call"] = .object(["tool": .string("app"), "input": .object([
                    "action": .string("chat.search"), "args": .object(args)])])
            }
        }
        if let authorFilter, !authorFilter.isEmpty { response["author"] = .string(authorFilter) }
        if sort != "relevance", !exactMode, !query.isEmpty {
            response["search_hint"] = .string(
                "Chronological sorting includes partial word matches in hybrid/continuity mode. Use mode: exact to find the whole query phrase.")
        }
        if scopeResolutionFailed || listingFailed || !unreadableSessions.isEmpty || !malformedRows.isEmpty || !undatedMatches.isEmpty {
            response["coverage_note"] = .string("""
                Some evidence could not be searched or dated. Missing results do not establish absence; coverage applies only to the reported \
                search scope.
                """)
        }
        if offset + out.count < selectableCount {
            response["next_offset"] = .int(Int64(offset + out.count))
            var args = input.filter { !$0.key.hasPrefix("__") && $0.key != "current_session_id" }
            args["offset"] = response["next_offset"]
            response["next_call"] = .object(["tool": .string("app"), "input": .object([
                "action": .string("chat.search"), "args": .object(args)])])
        }
        if let currentSessionId, !currentSessionId.isEmpty {
            response["current_session_id"] = .string(currentSessionId)
        }
        if let resolvedPreviousSessionId {
            response["previous_session_id"] = .string(resolvedPreviousSessionId)
        }
        return .object(response)
    }
}
