import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `CodexSessions+Story.swift` | List Codex chats by their head and last ask, read one thread's saved turns as exchanges, and prove what one exact client message got |

extension CodexSessions {
    struct Asking: Sendable {
        let agent: String
        let jobs: [AgentJob]
        let mine: Set<String>
        var assigned: [AgentJob] = []
        let source: Source?
        let room: SessionStory.Room
        var reading: SessionStory.Reading? = nil
    }

    private struct Cursor {
        let server: String?
        let after: String?

        init(_ value: JSONValue?) {
            let text = value?.nonblankString
            let parts = text?.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false) ?? []
            if parts.count == 2, let turn = SessionStory.identifier(.string(String(parts[0]))) {
                after = turn
                server = parts[1].isEmpty ? nil : String(parts[1])
            } else {
                after = nil
                server = text
            }
        }

        static func text(after turn: String?, on server: String?) -> String? {
            turn.map { $0 + "@" + (server ?? "") } ?? server
        }
    }

    private static func stands(_ row: Fields, id: String, job: AgentJob?, local: Presences.CodexLook) -> SessionStory.Standing {
        let status = row["status"]?.objectValue
        switch status?["type"]?.stringValue {
        case "active"?: return status?["activeFlags"]?.arrayValue?.isEmpty == false ? .waiting : .working
        case "idle"?: return job == nil ? .idle : .working
        case "systemError"?: return .failed
        default: return job == nil ? local.standing(id, path: row["path"]?.nonblankString) : .working
        }
    }

    private static func head(_ row: Fields, jobs: [AgentJob], local: Presences.CodexLook) throws -> CodexThread {
        guard let id = SessionStory.identifier(row["id"]) else { throw JobDoorFailure("Codex returned a thread without a valid ID.") }
        let here = local.presences.first { $0.session == id }
        let job = here.flatMap { current in jobs.first { !$0.state.isTerminal && Presence.Commission($0).holds(current) } }
        let standing = stands(row, id: id, job: job, local: local)
        let preview = SessionWords(row["preview"]?.stringValue ?? "").text
        var entry = CodexThread(id, SessionStory.Head(title: row["name"]?.nonblankString ?? (preview.isEmpty ? nil : preview), folder: row["cwd"]?.nonblankString,
                                                      model: row["model"]?.nonblankString, began: SessionStory.stamp(seconds: row["createdAt"]?.doubleValue),
                                                      moved: SessionStory.stamp(seconds: row["updatedAt"]?.doubleValue), standing: standing))
        entry.question = here?.question
        entry.activeJob = job?.id
        return entry
    }

    static func list(_ input: Fields, rpc: JobRPC, asking: Asking, local: Presences.CodexLook,
                     story: @Sendable (Fields, String, Int) async throws -> CodexThread) async throws -> CodexThreads {
        let archived = input["archived"] == .bool(true)
        var params = catalog(archived: archived)
        params.merge(try page(input, defaultCount: 10, maximum: 25)) { _, new in new }
        let search = input["search"]?.nonblankString
        let prefix = "exec:"
        let cursor = params["cursor"]?.nonblankString
        let programs = search == nil && cursor?.hasPrefix(prefix) == true
        if let search { params["searchTerm"] = .string(search) }
        else if programs {
            params["sourceKinds"] = .array([.string("exec")])
            params["cursor"] = cursor.flatMap { String($0.dropFirst(prefix.count)).trimmedNonEmpty }.map(JSONValue.string)
        } else {
            params["sourceKinds"] = .array([.string("cli"), .string("vscode"), .string("appServer")])
        }
        let result = try await rpc.request("thread/list", params)
        guard let data = result.objectValue?["data"]?.arrayValue else { throw JobDoorFailure("Unreadable Codex session list.") }
        var next = result.objectValue?["nextCursor"]?.nonblankString
        if programs { next = next.map { prefix + $0 } }
        else if search == nil && next == nil {
            if data.isEmpty {
                var more = input
                more["cursor"] = .string(prefix)
                return try await list(more, rpc: rpc, asking: asking, local: local, story: story)
            }
            next = prefix
        }
        let rows = data.map { $0.objectValue ?? [:] }
        let newest: [Int: Newest] = await withTaskGroup(of: (Int, Newest).self) { group in
            for (index, row) in rows.enumerated() {
                guard let thread = SessionStory.identifier(row["id"]) else { continue }
                group.addTask { (index, await Newest(thread, rpc: rpc)) }
            }
            return await group.reduce(into: [Int: Newest]()) { $0[$1.0] = $1.1 }
        }
        try Task.checkCancellation()
        let sessions = try rows.enumerated().map { index, row -> CodexThread in
            var entry = try head(row, jobs: asking.jobs, local: local)
            if let newest = newest[index] { lastAsked(newest, mine: asking.mine, into: &entry) }
            return entry
        }
        var answer = CodexThreads(sessions: sessions, nextCursor: next, archived: archived)
        if let search, input["cursor"]?.nonblankString == nil, next == nil, let pick = SessionStory.pick(search, titles: sessions.map(\.title)) {
            let thread = sessions[pick.index].thread
            answer.picked = .init(thread: thread, why: pick.why)
            do {
                answer.story = try await story(rows[pick.index], thread, SessionStory.size(answer))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                answer.storyUnavailable = error.localizedDescription
            }
        }
        return answer
    }

    private struct Newest: Sendable {
        let read: Bool
        let turn: Fields?

        init(_ thread: String, rpc: JobRPC) async {
            let params: Fields = ["threadId": .string(thread), "limit": .int(1), "sortDirection": .string("desc"), "itemsView": .string("summary")]
            let page = try? await OperationWaitBudget.withDeadline(seconds: 8) { _ in try await rpc.request("thread/turns/list", params) }
            let rows = page?.objectValue?["data"]?.arrayValue
            read = rows != nil
            var newest = rows?.first.flatMap(historyTurn)
            if let saved = newest, savedState(saved) != .ended(.completed) { newest = (try? await told(saved, thread: thread, rpc: rpc)) ?? saved }
            turn = newest
        }
    }

    private static func told(_ turn: Fields, thread: String, rpc: JobRPC) async throws -> Fields {
        guard let id = turn["id"]?.nonblankString else { return turn }
        var params: Fields = ["threadId": .string(thread), "turnId": .string(id), "limit": .int(100), "sortDirection": .string("asc"),
                              "deferImages": .bool(true), "deferOutput": .object(["commandExecution": .bool(true), "mcpToolCall": .bool(true)])]
        var items: [JSONValue] = [], cursors = Set<String>()
        while true {
            let page: JSONValue
            do { page = try await rpc.request("thread/items/list", params) }
            catch let refusal as JobDoorFailure where refusal.isRefusedRequest { return turn }
            guard let rows = page.objectValue?["data"]?.arrayValue else { throw JobDoorFailure("Unreadable Codex items.") }
            for row in rows.compactMap(\.objectValue) {
                guard var item = row["item"]?.objectValue else { throw JobDoorFailure("Incomplete Codex item.") }
                item["startedAtMs"] = item["startedAtMs"] ?? row["startedAtMs"]
                items.append(.object(item))
            }
            guard let next = page.objectValue?["nextCursor"]?.nonblankString else { break }
            guard cursors.insert(next).inserted else { throw JobDoorFailure("Codex repeated an item cursor.") }
            params["cursor"] = .string(next)
        }
        var whole = turn
        if !items.isEmpty { whole["items"] = .array(items) }
        return whole
    }

    private static func lastAsked(_ newest: Newest, mine: Set<String>, into entry: inout CodexThread) {
        guard newest.read else { entry.lastAskedUnavailable = true; return }
        guard let turn = newest.turn else { return }
        let told = exchange(of: turn, id: "", mine: mine, standing: SessionStory.Standing(rawValue: entry.standing))
        entry.latest = told.latest
        guard let asked = told.trail.asked.first?.asked ?? told.asked, !asked.isEmpty else { return }
        entry.lastAsked = SessionStory.clip(asked.line, 300).text
        entry.lastAskedAt = told.at
    }

    private static func exchange(of turn: Fields, id: String, mine: Set<String>, standing: SessionStory.Standing?) -> SessionStory.Exchange {
        let items = JSONValue.objectArray(turn["items"])
        var exchange = SessionStory.Exchange()
        exchange.at = SessionStory.stamp(seconds: turn["startedAt"]?.doubleValue)
        var later: [Int: SessionWords] = [:]
        for (place, message) in items.enumerated() where message["type"] == .string("userMessage") {
            let own = message["clientId"]?.stringValue.map { mine.contains($0.lowercased()) } == true
            let words = own ? SessionWords() : SessionWords(content: message["content"])
            if own, exchange.asked == nil {
                exchange.by = SessionStory.throughNativeAgent
                exchange.asked = words
            } else if words.isEmpty {
                for label in own ? [SessionWords.peer] : words.notices { exchange.notices[label, default: 0] += 1 }
            } else if exchange.asked == nil {
                exchange.asked = words
            } else {
                later[place] = words
            }
        }
        if exchange.asked == nil { exchange.by = exchange.notices.keys.sorted().first }
        let status = turn["status"]?.stringValue
        if status == "completed" { exchange.answer = items.reversed().lazy.compactMap(finalAnswer).first { !$0.isEmpty }.map(Told.init) }
        if exchange.answer == nil {
            exchange.lastSaid = items.last(where: { $0["type"] == .string("agentMessage") && $0["text"]?.nonblankString != nil })?["text"]?.stringValue.map(Told.init)
        }
        var latest = (exchange.answer ?? exchange.lastSaid)?.text
        for (place, item) in items.enumerated().reversed() {
            let at = SessionStory.stamp(seconds: item["startedAtMs"]?.doubleValue.map { $0 / 1_000 })
            if let words = later[place] { exchange.trail.asked(words, at: at) }
            guard item["type"] == .string("agentMessage"), let words = item["text"]?.nonblankString else { continue }
            if let held = latest, Told(words).text == held { latest = nil; continue }
            exchange.trail.said(words, at: at)
        }
        switch savedState(turn) {
        case .ended(.completed): exchange.ended = .answered
        case .ended(.failed):
            exchange.ended = .failed
            exchange.why = turn["error"]?.objectValue?["message"]?.nonblankString.map(Told.init)
        case .ended(.interrupted): exchange.ended = .stopped
        case .running where standing != nil && standing != .closed: exchange.ended = standing == .waiting ? .waiting : .going
        case .interruptRequested where standing == .working: exchange.ended = .going
        case .running where standing == nil: break
        case .interruptRequested, .running: exchange.why = Told("Interrupted, with no confirmed end.")
        case .incomplete, .unknown: break
        }
        if [.answered, .stopped, .failed].contains(exchange.ended) {
            exchange.endedAt = SessionStory.stamp(seconds: turn["completedAt"]?.doubleValue)
            exchange.seconds = turn["durationMs"]?.doubleValue.map { $0 / 1_000 }
        }
        if standing != nil, exchange.ended == .answered {
            let questions = items.reversed().lazy.map { JSONValue.objectArray($0["questions"]).compactMap { $0["title"]?.nonblankString } }
                .first { !$0.isEmpty }
            if let questions {
                exchange.ended = .waiting
                exchange.question = Told(questions.joined(separator: "\n"))
            }
        }
        exchange.changed = changes(items)
        exchange.evidence.turn = id
        return exchange
    }

    static func changes(_ items: [Fields], addingTo previous: SessionStory.Changed = .init()) -> SessionStory.Changed {
        var changed = previous
        for item in items where item["type"] == .string("fileChange") && item["status"] == .string("completed") {
            for file in JSONValue.objectArray(item["changes"]) { changed.file(file["path"]?.stringValue, in: nil) }
        }
        return changed
    }

    static func read(_ id: String, saved: Fields, input: Fields, client: String?, rpc: JobRPC, asking: Asking, local: Presences.CodexLook) async throws -> CodexThread {
        var entry = try head(saved, jobs: asking.jobs, local: local)
        if input["archived"] == .bool(true) { entry.archived = true }
        let standing = SessionStory.Standing(rawValue: entry.standing) ?? .unknown
        var params: Fields = ["threadId": .string(id), "sortDirection": .string("desc"), "itemsView": .string("summary")]
        let (mark, from) = try SessionStory.Position.since(input["since"], session: id)
        let since = try mark.map { try SessionStory.Position($0, session: id) }
        if input["since"] != nil && client != nil { throw JobRefusal("Use since for news or client_id for a queued reply.") }
        if let client { return try await delivery(client, thread: id, entry: entry, params: params, input: input, rpc: rpc, asking: asking) }
        params["limit"] = .int(10)
        var met = false
        let start = Cursor(input["cursor"])
        var page = SessionStory.Page(room: asking.room, limit: try SessionStory.limit(input, asking.room), updates: since != nil, previous: asking.reading?.previous, from: from)
        var server = start.server, passing = start.after, last = start.after
        var cursors = Set([server].compactMap(\.self))
        var next: String?
        let watches = asking.jobs.filter { $0.send != nil }
        reading: for request in 1...4 {
            params["cursor"] = server.map(JSONValue.string)
            let result = try await rpc.request("thread/turns/list", params)
            guard let rows = result.objectValue?["data"]?.arrayValue else { throw JobDoorFailure("Unreadable Codex turns.") }
            let turns = try await observed(rows, client: nil, watches: watches, source: asking.source)
            let older = result.objectValue?["nextCursor"]?.nonblankString
            for observed in turns {
                var turn = observed
                if let skipped = passing {
                    if turn.id == skipped { passing = nil }
                    continue
                }
                let newest = page.rows.isEmpty && input["cursor"] == nil
                if page.rows.isEmpty || !(page.seeking || page.full) || turn.id == since?.anchor { turn.turn = try await told(turn.turn, thread: id, rpc: rpc) }
                var unchanged = false
                if newest || turn.id == since?.anchor {
                    let digest = String(try JSONValue.object(turn.turn).serializedSHA256().prefix(24))
                    if newest { entry.through = SessionStory.Position.text(session: id, anchor: turn.id, check: digest) }
                    if let since, turn.id == since.anchor {
                        met = true
                        unchanged = since.check == digest
                        if unchanged, !page.seeking { break reading }
                    }
                }
                var exchange = telling(turn, asking: asking, standing: newest ? standing : nil)
                exchange.cursor = Cursor.text(after: last, on: server)
                let taken = page.take(exchange, id: SessionStory.identifier(turn.turn["id"]), unchanged: unchanged || next != nil)
                if !taken, next == nil { next = Cursor.text(after: last, on: server) }
                if met || (next != nil && !page.seeking) { break reading }
                last = turn.id
            }
            guard let older else { break }
            guard cursors.insert(older).inserted else { throw JobDoorFailure("Codex repeated a turn cursor.") }
            server = older
            if passing == nil { last = nil }
            if next == nil, request == 4 || page.full { next = Cursor.text(after: passing, on: older) }
            if page.full && !page.seeking { break }
        }
        if page.past { next = nil }
        if since != nil, !met, next == nil {
            entry.detail = "I couldn’t find that point. These are the saved turns I could read."
        }
        entry.earlierAsk = page.earlierAsk
        if page.seeking || (page.previous != nil && page.head == nil && !met) {
            entry.detail = "I couldn’t verify the earlier ask in the turns I could read."
        }
        if entry.detail == nil || since == nil { asking.reading?.reached(page, through: entry.through) }
        if passing != nil, next == nil { throw JobRefusal("That cursor's turn is no longer in this Codex thread. Read it without a cursor.") }
        (entry.exchanges, entry.clipped, entry.nextCursor) = (page.rows, page.clipped, next)
        guard input["cursor"] == nil, entry.archived != true else { return entry }
        return try await pickups(entry, watches: watches, rpc: rpc)
    }

    private static func telling(_ turn: Observed, asking: Asking, standing: SessionStory.Standing?) -> SessionStory.Exchange {
        var told = exchange(of: turn.turn, id: turn.id, mine: asking.mine, standing: standing)
        told.evidence.trace(asking.assigned.filter { $0.codexTurn == turn.id })
        if turn.unconfirmed { told.evidence.completion = "unconfirmed" }
        if !turn.watches.isEmpty { told.evidence.nativeagentWatches = turn.watches }
        return told
    }

    private static func delivery(_ client: String, thread id: String, entry head: CodexThread, params base: Fields, input: Fields,
                                 rpc: JobRPC, asking: Asking) async throws -> CodexThread {
        var entry = head
        let standing = SessionStory.Standing(rawValue: head.standing)
        var params = base.merging(try page(input, defaultCount: 3, maximum: 10)) { _, new in new }
        params["cursor"] = Cursor(input["cursor"]).server.map(JSONValue.string)
        var cursors = Set([params["cursor"]?.stringValue].compactMap(\.self))
        var queueFailure: (any Error)?
        var checked = 0
        (entry.exchanges, entry.clipped) = ([], false)
        for index in 0..<4 {
            let result = try await rpc.request("thread/turns/list", params)
            guard let rows = result.objectValue?["data"]?.arrayValue else { throw JobDoorFailure("Unreadable Codex turns.") }
            let next = result.objectValue?["nextCursor"] ?? .null
            let match = try await observed(rows, client: client, watches: asking.jobs.filter { $0.send != nil }, source: asking.source).first
            checked += rows.count
            entry.nextCursor = next.nonblankString
            if let match {
                let newest = index == 0 && params["cursor"] == nil && rows.first.flatMap(historyTurn)?["id"] == .string(match.id)
                var told = telling(match, asking: asking, standing: newest ? standing : nil)
                told.evidence.savedStatus = match.status
                var page = SessionStory.Page(room: asking.room, limit: 1)
                _ = page.take(told)
                (entry.exchanges, entry.clipped) = (page.rows, page.clipped)
                entry.delivery = match.answer != nil && !match.unconfirmed ? "answered" : "turn_observed"
                return entry
            }
            if index == 0, input["archived"] != .bool(true) {
                do {
                    if let queued = try await pending(client, thread: id, rpc: rpc) {
                        (entry.delivery, entry.queuedID) = ("queued", queued)
                        return entry
                    }
                } catch let refusal as JobRefusal {
                    throw refusal
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    queueFailure = error
                }
            }
            if next == .null { break }
            guard let cursor = next.nonblankString else { throw JobDoorFailure("Unreadable Codex turn cursor.") }
            guard cursors.insert(cursor).inserted else { throw JobDoorFailure("Codex repeated a turn cursor.") }
            params["cursor"] = .string(cursor)
        }
        (entry.delivery, entry.checkedTurns) = ("unconfirmed", checked)
        if let known = asking.jobs.first(where: { $0.attempt?.id == client && $0.codexTurn != nil }) {
            entry.delivery = "turn_observed"
            entry.detail = known.messageWord + ". The saved turn is outside this reading."
            return entry
        }
        let detail = "I haven’t seen this client ID in the \(checked) turns I could read. A matching turn confirms pickup."
        if let next = entry.nextCursor {
            var args: Fields = ["agent": .string(asking.agent), "thread": .string(id), "client_id": .string(client),
                                "cursor": .string(next)]
            args["archived"] = input["archived"]
            args["limit"] = input["limit"]
            entry.nextCall = DoorCall("codex.read", args)
            let queue = queueFailure.map { " The queue read failed: " + $0.localizedDescription } ?? ""
            entry.detail = detail + " Older turns remain. Do not resend an unconfirmed message." + queue
        } else {
            if let queueFailure { throw queueFailure }
            entry.detail = detail + " The saved history ends here. Do not resend an unconfirmed message."
        }
        return entry
    }
}
