import Foundation
import PersistenceCore
// Blueprint: | `CodexSessions+Reading.swift` | Codex threads and saved turns, how the turn of one exact attempt stands, and exact client matches that can wake the commissioning conversation’s active watch. |

extension CodexSessions {
    static func historyTurn(_ row: JSONValue) -> Fields? {
        row.objectValue?["turn"]?.objectValue ?? row.objectValue
    }

    static func confirmedCompletion(_ turn: Fields) -> Bool {
        turn["status"] == .string("completed") && turn["completedAt"]?.exactIntegerValue != nil
    }

    enum Earlier: Sendable {
        case ended(AgentJobs.SendEnding)
        case running(String)
    }

    static func earlier(_ attempt: AgentJob.Attempt, thread: String, rpc: JobRPC) async throws -> Earlier {
        func open(_ why: String, _ lost: AgentJob.Sight.Why) -> Earlier {
            .ended(AgentJobs.SendEnding(.unknown(why + " in thread \(thread), so how it ended is not confirmed.", lost: lost)))
        }
        func standing(_ row: Fields, _ turn: String) -> Earlier {
            let items = (row["items"]?.arrayValue ?? []).compactMap(\.objectValue)
            if confirmedCompletion(row) {
                return .ended(AgentJobs.SendEnding(.finished, answer: items.reversed().lazy.compactMap(finalAnswer).first, called: turn, changed: changes(items).recorded))
            }
            switch row["status"]?.stringValue {
            case "failed"?: return .ended(AgentJobs.SendEnding(.failed("the Codex turn failed"), answer: said(items), called: turn, changed: changes(items).recorded))
            case "inProgress"?: return .running(turn)
            case "interrupted"? where !awaitingEnd(row):
                return .ended(AgentJobs.SendEnding(.stopped("its Codex turn was interrupted"), answer: said(items), called: turn, changed: changes(items).recorded))
            default: return open("Turn \(turn) has no confirmed end", .unreadable)
            }
        }
        var params: Fields = ["threadId": .string(thread), "limit": .int(10), "sortDirection": .string("desc"), "itemsView": .string("summary")]
        var cursors = Set<String>()
        var found: (row: Fields, turn: String)?
        while true {
            let page = try await rpc.request("thread/turns/list", params)
            guard let rows = page.objectValue?["data"]?.arrayValue else { throw JobDoorFailure("Unreadable Codex turns.") }
            var reached = false
            for row in rows.compactMap(historyTurn) {
                guard let turn = row["id"]?.nonblankString else { throw JobDoorFailure("Incomplete Codex turn.") }
                if let called = attempt.called {
                    if turn == called { return standing(row, turn) }
                    continue
                }
                if sent(attempt.id, in: (row["items"]?.arrayValue ?? []).compactMap(\.objectValue)) {
                    guard found == nil else { return open("Its message is in more than one turn", .ambiguous) }
                    found = (row, turn)
                }
                if turn == attempt.after { reached = true; break }
            }
            guard !reached, let next = page.objectValue?["nextCursor"]?.nonblankString else {
                return found.map { standing($0.row, $0.turn) } ?? open("Its message is not among the saved turns", .unmatched)
            }
            guard cursors.insert(next).inserted else { throw JobDoorFailure("Codex repeated a turn cursor.") }
            params["cursor"] = .string(next)
        }
    }

    static func sent(_ client: String, in items: [Fields]) -> Bool {
        items.contains { $0["type"] == .string("userMessage") && $0["clientId"] == .string(client) }
    }

    static func said(_ items: [Fields]) -> String? {
        let words = items.compactMap { $0["type"] == .string("agentMessage") ? $0["text"]?.nonblankString : nil }
        return words.isEmpty ? nil : words.joined(separator: "\n\n")
    }

    static func finalAnswer(_ item: Fields) -> String? {
        guard item["type"] == .string("agentMessage"),
              item["phase"] == nil || item["phase"] == .null || item["phase"] == .string("final_answer") else { return nil }
        return item["text"]?.stringValue
    }

    static func page(_ input: Fields, defaultCount: Int, maximum: Int) throws -> Fields {
        let asked = input["limit"]?.exactIntegerValue ?? defaultCount
        guard asked >= 1 else { throw JobRefusal("Use a limit from 1 to \(maximum).") }
        let count = min(asked, maximum)
        var params: Fields = ["limit": .int(Int64(count))]
        if let cursor = input["cursor"]?.nonblankString { params["cursor"] = .string(cursor) }
        return params
    }

    static func catalog(archived: Bool) -> Fields {
        ["currentAccountOnly": .bool(true), "archived": .bool(archived), "modelProviders": .array([]),
         "sortKey": .string("updated_at"), "sourceKinds": .array(["cli", "vscode", "exec", "appServer"].map(JSONValue.string))]
    }

    static func shortID(_ value: JSONValue?) -> String? {
        guard let id = value?.nonblankString, id.utf8.count < 36, id.first?.isHexDigit == true,
              id.allSatisfy({ $0.isHexDigit || $0 == "-" }) else { return nil }
        return id.lowercased()
    }

    static func thread(startingWith prefix: String, archived: Bool, rpc: JobRPC) async throws -> Fields {
        var params = catalog(archived: archived)
        var cursors = Set<String>()
        var match: Fields?
        while true {
            try Task.checkCancellation()
            let response = try await rpc.request("thread/list", params)
            guard let page = response.objectValue, let rows = page["data"]?.arrayValue else {
                throw JobDoorFailure("I couldn't read the Codex session list.")
            }
            for row in rows {
                guard let fields = row.objectValue, let id = identifier(fields["id"]) else {
                    throw JobDoorFailure("A Codex session has no readable ID.")
                }
                guard id.hasPrefix(prefix) else { continue }
                if let match, identifier(match["id"]) != id {
                    throw JobRefusal("Several threads start that way. Use a longer ID from codex.sessions.")
                }
                match = fields
            }
            guard let cursor = page["nextCursor"], cursor != .null else { break }
            guard let next = cursor.nonblankString, cursors.insert(next).inserted else {
                throw JobDoorFailure("I couldn't follow the Codex session list to its end.")
            }
            params["cursor"] = cursor
        }
        guard let match else { throw JobRefusal("No matching thread in this account and archive scope. Check codex.sessions.") }
        return match
    }

    static func thread(_ id: String, archived: Bool, rpc: JobRPC) async throws -> Fields {
        var params = catalog(archived: archived)
        params["includedThreadIds"] = .array([.string(id)])
        params["limit"] = .int(1)
        let response = try await rpc.request("thread/list", params)
        guard let row = response.objectValue?["data"]?.arrayValue?.first?.objectValue,
              row["id"] == .string(id) else {
            throw JobRefusal("No exact match in the selected account's \(archived ? "archived" : "current") Codex sessions. Check codex.sessions.")
        }
        return row
    }

    private static func submissions(_ thread: String, rpc: JobRPC) async throws -> [Fields] {
        let response = try await rpc.request("thread/queue/list", ["threadId": .string(thread), "limit": .int(100)])
        guard let entries = response.objectValue?["data"]?.arrayValue else { throw JobDoorFailure("Unreadable Codex queue.") }
        return entries.compactMap(\.objectValue)
    }

    private static func queuedID(_ client: String, in entries: [Fields]) throws -> String? {
        let matching = entries.filter { $0["clientUserMessageId"] == .string(client) }
        guard matching.count <= 1 else { throw JobRefusal("Ambiguous queued message ID.") }
        return matching.first?["id"]?.nonblankString
    }

    static func pending(_ client: String, thread: String, rpc: JobRPC) async throws -> String? {
        try await queuedID(client, in: submissions(thread, rpc: rpc))
    }

    static func pickups(_ thread: CodexThread, watches: [AgentJob], rpc: JobRPC) async throws -> CodexThread {
        let seen = Set((thread.exchanges ?? []).flatMap { $0.nativeagentWatches ?? [] }.map(\.job))
        let waiting = watches.filter { $0.codexTurn == nil && $0.attempt?.sent != nil && !seen.contains($0.id) }
        guard !waiting.isEmpty else { return thread }
        var answer = thread
        let entries: [Fields]
        do { entries = try await submissions(thread.thread, rpc: rpc) }
        catch is CancellationError { throw CancellationError() }
        catch {
            try Task.checkCancellation()
            answer.detail = "I couldn’t check the Codex queue. " + error.localizedDescription
            entries = []
        }
        var pickup: [CodexThread.Pickup] = []
        for job in waiting {
            guard let client = job.attempt?.id else { continue }
            let found: String?
            do { found = try queuedID(client, in: entries) }
            catch { answer.detail = error.localizedDescription; found = nil }
            let queued = found != nil && found == job.codexQueue?.id
            pickup.append(.init(job: job.id, clientID: client, state: queued ? "queued" : "unconfirmed"))
        }
        answer.pickup = pickup
        return answer
    }

    struct Observed: Sendable {
        let id: String
        let turn: Fields
        let status: String
        let watches: [SessionExchange.Watch]

        var unconfirmed: Bool { status == "completed" && !CodexSessions.confirmedCompletion(turn) }
        var answer: String? {
            status == "completed" ? JSONValue.objectArray(turn["items"]).reversed().lazy.compactMap(CodexSessions.finalAnswer).first : nil
        }
    }

    static func observed(_ rows: [JSONValue], client: String?, watches: [AgentJob], source: Source?) async throws -> [Observed] {
        var turns: [Observed] = []
        var seen = Set<String>(), refresh = Set<String>()
        for row in rows {
            guard let turn = historyTurn(row), let turnID = turn["id"]?.nonblankString,
                  let status = turn["status"]?.nonblankString, let items = turn["items"]?.arrayValue else {
                throw JobDoorFailure("Incomplete Codex turn.")
            }
            let messages = items.compactMap(\.objectValue).filter { $0["type"] == .string("userMessage") }
            if let client, !messages.contains(where: { $0["clientId"] == .string(client) }) { continue }
            if client != nil, !turns.isEmpty { throw JobRefusal("Multiple Codex turns match that client ID. No answer selected.") }
            let complete = confirmedCompletion(turn)
            let watching = watches.compactMap { job -> SessionExchange.Watch? in
                guard case .codex? = job.send, let sent = job.attempt?.id else { return nil }
                let exact = messages.contains { $0["clientId"] == .string(sent) }
                let unique = exact && seen.insert(job.id).inserted
                if exact && !unique { refresh.remove(job.id) }
                guard job.codexTurn.map({ $0 == turnID }) ?? exact else { return nil }
                if let source, complete || job.codexTurn == nil, unique, identifier(turn["id"]) != nil,
                   (try? DataRootLife.isCurrent(job.lifeID, in: source.root)) == true {
                    refresh.insert(job.id)
                }
                let state = job.codexTurn == nil ? "turn_observed" : job.progressState
                return .init(job: job.id, state: state, clientID: sent, readWith: job.readWith,
                             stop: status == "interrupted" && awaitingEnd(turn) ? "unconfirmed" : nil)
            }
            turns.append(Observed(id: turnID, turn: turn, status: status, watches: watching))
        }
        if let source {
            for job in refresh where !Task.isCancelled { await AgentJobFlights.shared.refreshCodex(job, source: source) }
        }
        return turns
    }
}
