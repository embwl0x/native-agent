import Foundation
import PersistenceCore
// Blueprint: | `CodexSessions+Reading.swift` | Paged Codex history and exact client matches that can wake the commissioning conversation’s active watch. |

extension CodexSessions {
    static func historyTurn(_ row: JSONValue) -> Fields? {
        row.objectValue?["turn"]?.objectValue ?? row.objectValue
    }

    static func confirmedCompletion(_ turn: Fields) -> Bool {
        turn["status"] == .string("completed") && turn["completedAt"]?.exactIntegerValue != nil
    }

    static func finalAnswer(_ item: Fields) -> String? {
        guard item["type"] == .string("agentMessage"),
              item["phase"] == nil || item["phase"] == .null || item["phase"] == .string("final_answer") else { return nil }
        return item["text"]?.stringValue
    }

    private static func page(_ input: Fields, defaultCount: Int, maximum: Int) throws -> Fields {
        let asked = input["limit"]?.exactIntegerValue ?? defaultCount
        guard asked >= 1 else { throw JobRefusal("Use a limit from 1 to \(maximum).") }
        let count = min(asked, maximum)
        var params: Fields = ["limit": .int(Int64(count))]
        if let cursor = input["cursor"]?.nonblankString { params["cursor"] = .string(cursor) }
        return params
    }

    private static func catalog(archived: Bool) -> Fields {
        ["currentAccountOnly": .bool(true), "archived": .bool(archived), "modelProviders": .array([]),
         "sortKey": .string("updated_at"), "sourceKinds": .array(["cli", "vscode", "exec", "appServer"].map(JSONValue.string))]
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

    private static func summary(_ row: Fields, jobs: [AgentJob]) throws -> Fields {
        guard let id = identifier(row["id"]) else { throw JobDoorFailure("Codex returned a thread without a valid ID.") }
        let name = row["name"]?.nonblankString ?? row["preview"]?.nonblankString ?? ""
        var fields: Fields = ["thread": .string(id), "title": .string(String(name.prefix(160))),
                              "updated_at": row["updatedAt"] ?? .null, "cwd": row["cwd"] ?? .null]
        if let model = row["model"]?.nonblankString { fields["model"] = .string(model) }
        let state = row["status"]?.objectValue?["type"]?.stringValue
        fields["runtime"] = .string(state == "notLoaded" ? "unknown" : state ?? "unknown")
        if let job = jobs.first(where: { !$0.state.isTerminal && ($0.codexThread == id || $0.session == id) }) {
            fields["active_job"] = .string(job.id)
            fields["runtime"] = .string("nativeagent_job")
        }
        return fields
    }

    static func list(_ input: Fields, rpc: JobRPC, root: URL, independent: Bool) async throws -> Fields {
        let archived = input["archived"] == .bool(true)
        var params = catalog(archived: archived)
        params.merge(try page(input, defaultCount: 10, maximum: 25)) { _, new in new }
        if let search = input["search"]?.nonblankString { params["searchTerm"] = .string(search) }
        let result = try await rpc.request("thread/list", params)
        guard let rows = result.objectValue?["data"]?.arrayValue else { throw JobDoorFailure("Unreadable Codex session list.") }
        let jobs = try independent ? [] : AgentJobStore(dataRoot: root).jobs()
        let sessions = try rows.map { row in JSONValue.object(try summary(row.objectValue ?? [:], jobs: jobs)) }
        return ["status": .string("ok"), "effects": .string("none"), "sessions": .array(sessions),
                "archived": .bool(archived), "next_cursor": result.objectValue?["nextCursor"] ?? .null]
    }

    static func read(_ id: String, saved: Fields, input: Fields, client: String?, agent: String, rpc: JobRPC, jobs: [AgentJob],
                     source: Source) async throws -> Fields {
        var fields = try summary(saved, jobs: jobs)
        let watches = jobs.filter { $0.send != nil }
        fields["status"] = .string("ok")
        fields["effects"] = .string("none")
        var params = try page(input, defaultCount: 3, maximum: 10)
        params["threadId"] = .string(id)
        params["sortDirection"] = .string("desc")
        params["itemsView"] = .string("summary")
        let archived = input["archived"] == .bool(true)
        let pageLimit = client == nil ? 1 : 4
        var cursors = Set([params["cursor"]?.stringValue].compactMap { $0 })
        var queueFailure: (any Error)?
        var checked = 0
        for index in 0..<pageLimit {
            let result = try await rpc.request("thread/turns/list", params)
            guard let rows = result.objectValue?["data"]?.arrayValue else { throw JobDoorFailure("Unreadable Codex turns.") }
            let next = result.objectValue?["nextCursor"] ?? .null
            let turns = try await turnViews(rows, client: client, watches: watches, source: source)
            checked += rows.count
            fields["next_cursor"] = next
            fields["turns"] = .array(turns)
            guard let client else { return fields }
            if let match = turns.first?.objectValue {
                fields["delivery"] = .string(match["answer"] != nil && match["completion"] == nil ? "answered" : "turn_observed")
                return fields
            }
            if index == 0, !archived {
                do {
                    if let queued = try await pending(client, thread: id, rpc: rpc) {
                        fields["delivery"] = .string("queued")
                        fields["queued_id"] = .string(queued)
                        return fields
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
        fields["delivery"] = .string("unconfirmed")
        fields["checked_turns"] = .int(Int64(checked))
        let detail = "No match in the \(checked) saved turns checked."
        if let client, let next = fields["next_cursor"]?.nonblankString {
            var args: Fields = ["agent": .string(agent), "thread": .string(id), "client_id": .string(client),
                                "cursor": .string(next)]
            args["archived"] = input["archived"]
            args["limit"] = input["limit"]
            fields["next_call"] = .object(["tool": .string("app"), "input": .object([
                "action": .string("codex.read"), "args": .object(args)])])
            let queue = queueFailure.map { " The queue read failed: " + $0.localizedDescription } ?? ""
            fields["detail"] = .string(detail + " Older turns remain. Do not resend an unconfirmed message." + queue)
        } else {
            if let queueFailure { throw queueFailure }
            fields["detail"] = .string(detail + " The saved history ends here. Do not resend an unconfirmed message.")
        }
        return fields
    }

    private static func turnViews(_ rows: [JSONValue], client: String?, watches: [AgentJob], source: Source) async throws -> [JSONValue] {
        var turns: [JSONValue] = []
        var seen = Set<String>(), refresh = Set<String>()
        for row in rows {
            guard let turn = historyTurn(row), let turnID = turn["id"]?.nonblankString,
                  let status = turn["status"]?.nonblankString, let items = turn["items"]?.arrayValue else {
                throw JobDoorFailure("Incomplete Codex turn.")
            }
            let events = items.compactMap(\.objectValue)
            let messages = events.filter { $0["type"] == .string("userMessage") }
            if let client, !messages.contains(where: { $0["clientId"] == .string(client) }) { continue }
            if client != nil, !turns.isEmpty { throw JobRefusal("Multiple Codex turns match that client ID. No answer selected.") }
            let complete = confirmedCompletion(turn)
            var view: Fields = ["turn": .string(turnID), "saved_status": .string(status)]
            let watching = watches.compactMap { job -> JSONValue? in
                guard case .codex(_, let sent)? = job.send else { return nil }
                let exact = messages.contains { $0["clientId"] == .string(sent) }
                let unique = exact && seen.insert(job.id).inserted
                if exact && !unique { refresh.remove(job.id) }
                guard job.codexTurn.map({ $0 == turnID }) ?? exact else { return nil }
                if complete, unique, identifier(turn["id"]) != nil,
                   (try? DataRootLife.isCurrent(job.lifeID, in: source.root)) == true {
                    refresh.insert(job.id)
                }
                var watch: Fields = ["job": .string(job.id), "client_id": .string(sent),
                                     "state": .string(job.progressState), "read_with": .object([
                    "action": .string("agent.read"), "args": .object(["agent": .string(job.agent), "job": .string(job.id)])])]
                if status == "interrupted", awaitingEnd(turn) { watch["stop"] = .string("unconfirmed") }
                return .object(watch)
            }
            if !watching.isEmpty { view["nativeagent_watches"] = .array(watching) }
            let words = messages.flatMap { $0["content"]?.arrayValue ?? [] }.compactMap { block -> String? in
                guard block.objectValue?["type"] == .string("text") else { return nil }
                return block.objectValue?["text"]?.stringValue
            }.joined(separator: "\n")
            if !words.isEmpty {
                view["user"] = .string(String(words.prefix(1600)))
                if words.count > 1600 { view["user_clipped"] = .bool(true) }
            }
            if status == "completed", !complete { view["completion"] = .string("unconfirmed") }
            if status == "completed", let answer = events.reversed().lazy.compactMap({ finalAnswer($0) }).first {
                let cap = rows.count == 1 || client != nil ? 16000 : 4000
                view["answer"] = .string(String(answer.prefix(cap)))
                if answer.count > cap { view["answer_clipped"] = .bool(true) }
            }
            turns.append(.object(view))
        }
        for job in refresh where !Task.isCancelled {
            await AgentJobFlights.shared.refreshCodex(job, source: source)
        }
        return turns
    }
}
