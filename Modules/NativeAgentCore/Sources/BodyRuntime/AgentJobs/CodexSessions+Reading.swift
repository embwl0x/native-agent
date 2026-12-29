import Foundation
import PersistenceCore
// Blueprint: | `CodexSessions+Reading.swift` | Codex threads and saved turns, how the turn of one exact attempt stands, and exact client matches that can wake the commissioning conversation’s active watch. |

extension CodexSessions {
    static func historyTurn(_ row: JSONValue) -> Fields? {
        row.objectValue?["turn"]?.objectValue ?? row.objectValue
    }

    struct TurnEvidence: Sendable {
        var children = Children()
        var words: String?
        var changes = SessionStory.Changed()

        var final: String?

        mutating func observe(_ items: [Fields]) {
            children.observe(items)
            words = CodexSessions.said(items) ?? words
            final = items.reversed().lazy.compactMap(CodexSessions.finalAnswer).first
            changes = CodexSessions.changes(items, addingTo: changes)
        }

        func ending(_ end: End, turn: String) -> AgentJobs.SendEnding {
            let outcome: JobOutcome = switch end {
            case .completed: .finished
            case .failed: .failed("The Codex turn failed.")
            case .interrupted: .stopped("The Codex turn was interrupted.")
            }
            return .init(outcome, answer: end == .completed ? final : words, called: turn, changed: changes.recorded)
        }
    }

    enum End: Equatable { case completed, failed, interrupted }

    enum SavedState: Equatable {
        case running, interruptRequested, incomplete, unknown
        case ended(End)

        var watching: Bool { self == .running || self == .interruptRequested }
    }

    static func savedState(_ turn: Fields) -> SavedState {
        let timed = turn["completedAt"]?.exactIntegerValue != nil
        switch turn["status"]?.stringValue {
        case "completed": return timed ? .ended(.completed) : .incomplete
        case "interrupted": return timed ? .ended(.interrupted) : .interruptRequested
        case "failed": return .ended(.failed)
        case "inProgress": return .running
        default: return .unknown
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
        ["currentAccountOnly": .bool(true), "archived": .bool(archived), "useStateDbOnly": .bool(true), "modelProviders": .array([]),
         "sortKey": .string("updated_at"), "sourceKinds": .array(["cli", "vscode", "exec", "appServer"].map(JSONValue.string))]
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
                guard let fields = row.objectValue, let id = SessionStory.identifier(fields["id"]) else {
                    throw JobDoorFailure("A Codex session has no readable ID.")
                }
                guard id.hasPrefix(prefix) else { continue }
                if let match, SessionStory.identifier(match["id"]) != id {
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
        var turn: Fields
        let status: String
        let watches: [SessionExchange.Watch]

        var unconfirmed: Bool { CodexSessions.savedState(turn) == .incomplete }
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
            let state = savedState(turn)
            let watching = watches.compactMap { job -> SessionExchange.Watch? in
                guard case .codex? = job.send, let sent = job.attempt?.id else { return nil }
                let exact = messages.contains { $0["clientId"] == .string(sent) }
                let unique = exact && seen.insert(job.id).inserted
                if exact && !unique { refresh.remove(job.id) }
                guard job.codexTurn.map({ $0 == turnID }) ?? exact else { return nil }
                if let source, state == .ended(.completed) || job.codexTurn == nil, unique, SessionStory.identifier(turn["id"]) != nil,
                   (try? DataRootLife.isCurrent(job.lifeID, in: source.root)) == true {
                    refresh.insert(job.id)
                }
                let progress = job.codexTurn == nil ? "turn_observed" : job.progressState
                return .init(job: job.id, state: progress, clientID: sent, readWith: job.readWith,
                             stop: state == .interruptRequested ? "unconfirmed" : nil)
            }
            turns.append(Observed(id: turnID, turn: turn, status: status, watches: watching))
        }
        if let source {
            for job in watches where refresh.contains(job.id) && !Task.isCancelled {
                if await AgentJobFlights.shared.refreshCodex(job.id, source: source) { continue }
                guard job.state == .working, job.attempt?.sight != nil, job.attempt?.stop == nil,
                      job.ending == nil, job.restored != true, job.contact == source.peer else { continue }
                await AgentJobs.watchSend(job, root: source.root, close: {}) {
                    try await AgentJobs.observe(job, watching: true, dataRoot: source.root)
                }
            }
        }
        return turns
    }
}
