import MacNerves
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import MindCore
// Blueprint: | `ToolDispatcher+WorkContext.swift` | `ToolDispatcher`: `impl_work_context` and the mail it reads |

extension ToolDispatcher {
    func impl_work_context(turn: Turn, invocation: ChatToolInvocation, input: WorkContextArgs) async throws -> JSONValue {
        let rawQuery = input.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawQuery.isEmpty, rawQuery.count <= 400 else {
            throw AutonomyGateError.toolDenied(reason: "work_context: give a work topic in 1–400 characters")
        }
        let query = try WorkContextQuery.topics([rawQuery], dataRoot: dataRoot)[0]
        guard !query.terms.isEmpty else {
            return .object([
                "status": .string("needs_topic"),
                "message": .string("Name the work to pick up, for example browser replies or the approved mockup."),
                "query": .string(rawQuery),
            ])
        }
        let limit = max(1, min(input.limit ?? 3, 4))
        let deskOffset = max(0, min(input.deskOffset ?? 0, 1_000_000))
        let historyOffset = max(0, min(input.historyOffset ?? 0, 1_000_000))
        var continuation: [String: JSONValue] = [:]
        continuation["session_id"] = input.sessionID.map(JSONValue.string)
        continuation["query"] = .string(rawQuery)
        continuation["limit"] = .int(Int64(limit))
        continuation["desk_offset"] = .int(Int64(deskOffset))
        continuation["history_offset"] = .int(Int64(historyOffset))
        let requestedSession = input.sessionID?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let session = requestedSession, !session.isEmpty {
            guard NativeAgentChatSessionID.normalizedPathComponent(session) != nil else {
                throw AutonomyGateError.toolDenied(reason: "work_context: invalid session_id")
            }
        }

        async let mail = workContextMail(turn: turn, invocation: invocation, query: query)
        async let history = searchChatHistory(
            input: SearchChatHistoryArgs(workQuery: query.text, sessionID: requestedSession?.isEmpty == false ? requestedSession : nil,
                                         limit: limit, offset: historyOffset), turn: turn, workContextQuery: query, excludingRunID: turn.run)
        let work: WorkContext.Work
        let past: WorkContext.History
        var partial = false
        do {
            let desk = try await DeskStore(dataRoot: dataRoot).readCirculation(at: Date())
            let state = desk.state
            lazy var peerName = deskPeerName()
            let matches = state.items.compactMap { item -> (item: DeskItem, score: Double)? in
                let searchable = [item.title, item.project, item.summary ?? ""]
                    + item.notes.suffix(3).map(\.text)
                let coverage = query.score(searchable.joined(separator: " "))
                guard coverage > 0 else { return nil }
                return (item, coverage + query.weight(of: query.matchedTerms(item.title)) * 0.2)
            }.sorted {
                if $0.score != $1.score { return $0.score > $1.score }
                if $0.item.status.isTerminal != $1.item.status.isTerminal { return !$0.item.status.isTerminal }
                if $0.item.updatedAt != $1.item.updatedAt { return $0.item.updatedAt > $1.item.updatedAt }
                return $0.item.handle < $1.item.handle
            }
            let items = matches.dropFirst(deskOffset).prefix(limit).map(\.item)
            let more = deskOffset + limit < matches.count
            var next = continuation
            next["desk_offset"] = .int(Int64(deskOffset + limit))
            work = .init(status: "ok", items: items.map {
                    DeskEntry($0, state: state, plans: desk.plan, dataRoot: dataRoot, peerName: { peerName($0) }, listed: true, showingNotes: true)
                }, matchedCount: matches.count, hasMore: more, offset: deskOffset, lastChange: state.generatedTs,
                nextRead: more ? DoorRead(tool: "work_context", arguments: next) : nil,
                meaning: "Desk readiness covers dependencies only. Records give no external verification or authority.")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            partial = true
            work = .init(status: "unavailable", nextRead: DoorRead(tool: "desk_read", arguments: [:]),
                         message: String(String(describing: error).prefix(600)))
        }
        do {
            let found = try await history
            var next = continuation
            next["history_offset"] = .int(Int64(historyOffset + found.returnedCount))
            if !found.coverage.complete { partial = true }
            past = .init(status: found.coverage.complete ? "ok" : "partial", excerpts: found.hits, hitCount: found.hitCount, hasMore: found.hasMore,
                searchedSessionCount: found.searchedSessionCount,
                nextRead: found.hasMore && found.returnedCount > 0 ? DoorRead(tool: "work_context", arguments: next) : nil,
                coverage: found.coverage, coverageNote: found.coverageNote, selectionPolicy: found.selectionPolicy,
                meaning: """
                    Historical excerpts balanced across work turns and the newest matching context. Recorded action activity helps ranking; it \
                    does not establish success or authority. Excerpts may contain proposals, superseded decisions or claims, not \
                    current-state verification or automatically the last agreement.
                    """)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            partial = true
            var read: [String: JSONValue] = ["query": .string(query.text), "scope": .string("all_sessions"), "mode": .string("continuity"),
                "sort": .string("newest"), "limit": .int(Int64(limit)), "offset": .int(Int64(historyOffset))]
            if let session = requestedSession, !session.isEmpty { read["session_id"] = .string(session) }
            past = .init(status: "unavailable", nextRead: DoorRead(tool: "search_chat_history", arguments: read),
                         message: String(String(describing: error).prefix(600)))
        }
        let mailResult = try await mail
        try Task.checkCancellation()
        let reply = ToolResult(mailResult)
        let lane = mailResult.objectValue
        if !reply.said("completed") || reply.status != lane?["status"]?.stringValue || lane?["accounts_not_listed"] != nil { partial = true }
        return try WorkContext(currentWork: work, supportingHistory: past, mail: mailResult, matchedTopic: query.text,
            matchingPolicy: """
                Desk and chat: whole topic words within 64 words, together at least half of what the topic says; a word says less the more of \
                what was ever said holds it. Incidental paths do not establish a topic \
                match unless the query asks for a path.
                """,
            coverage: """
                Bounded lexical recall of live Desk titles, projects, summaries and latest notes, plus saved chat message content. Apple Mail searches \
                sender and subject for the topic's most telling words with OR matching: newest first, up to five inbox messages from the last 90 days, \
                when Mail Read is allowed and ready. Mail bodies, Messages, Notes, memory, archived Desk records, files and \
                other external systems were not searched. No matches do not establish absence.
                """,
            nextStep: """
                Use the current record and dated excerpts to orient; open their exact read locators where agreement, completion or authority \
                needs confirmation. Nothing was resumed or repeated.
                """).answer(status: partial ? "partial" : "ok")
    }

    private func workContextMail(turn: Turn, invocation: ChatToolInvocation, query: WorkContextQuery) async throws -> JSONValue {
        let since = NativeTimestampFormat.plainZulu(Date().addingTimeInterval(-90 * 86_400))
        let input: [String: JSONValue] = ["query": .array(query.terms.filter(query.telling.contains).map(JSONValue.string)),
            "sort": .string("newest"), "limit": .int(5), "since": .string(since)]
        do {
            try Task.checkCancellation()
            let readiness = try await macIntegrationPermissionStore.readinessChecked()
            guard try await macIntegrationPermissionStore.allows(MacIntegrationID.mail, mode: .read) else {
                return .object(["status": .string("unavailable"), "message": .string(
                    readiness.refusal(integration: MacIntegrationID.mail, mode: .read)
                    ?? "Mail Read is off or unavailable; Mail was not searched.")])
            }
            guard let door = invocation.appDoor else {
                return .object(["status": .string("unavailable"),
                    "message": .string("I couldn’t search Apple Mail from here.")])
            }
            try Task.checkCancellation()
            let receipt = try await door.perform("app", ["action": .string("mail.search"), "args": .object(input)], turn, invocation)
            try Task.checkCancellation()
            return CanonicalToolNameDispatcher.actionResult(receipt, action: "mail.search")
        } catch {
            try Task.checkCancellation()
            return .object(["status": .string("unavailable"),
                "message": .string("Mail search is unavailable: " + String(error.localizedDescription.prefix(600)))])
        }
    }
}
