import Foundation
import PersistenceCore
// Blueprint: | `CodexSessions+Children.swift` | Follow the child threads spawned by the matched Codex turn, through their own turn records, and the commands its app-server still runs, before handing back its answer. |

extension CodexSessions {
    struct Children: Sendable {
        private var open = Set<String>()
        private var resolved = Set<String>()
        private var malformed = false
        private var reports: [String: String] = [:]
        private var failures = Set<String>()
        private var names: [String: String] = [:]
        private var commands = Set<String>()
        private var lines: [String: String] = [:]
        private var completed = Set<String>()

        var outstanding: Bool { malformed || !open.isEmpty || !commands.isEmpty }

        mutating func observe(_ items: [Fields]) {
            for item in items where item["type"] == .string("commandExecution") {
                guard let id = item["id"]?.nonblankString else {
                    if item["status"] == .string("inProgress") { malformed = true }
                    continue
                }
                switch item["status"]?.stringValue {
                case "inProgress" where !completed.contains(id):
                    commands.insert(id)
                    if let line = item["command"]?.nonblankString { lines[id] = line }
                case "completed", "failed", "declined":
                    commands.remove(id)
                    completed.insert(id)
                    lines[id] = nil
                default: break
                }
            }
            for item in items where item["type"] == .string("collabAgentToolCall") {
                let spawn = item["tool"] == .string("spawnAgent")
                let states = item["agentsStates"]?.objectValue ?? [:]
                let ids = item["receiverThreadIds"]?.arrayValue ?? []
                if spawn, item["status"] == .string("completed"), ids.isEmpty && states.isEmpty { malformed = true }
                for value in ids + states.keys.map(JSONValue.string) {
                    guard let id = SessionStory.identifier(value) else {
                        if spawn { malformed = true }
                        continue
                    }
                    if spawn, !resolved.contains(id) { open.insert(id) }
                    guard open.contains(id), let state = states[id]?.objectValue else { continue }
                    guard let status = state["status"]?.stringValue, ["completed", "errored", "interrupted", "shutdown"].contains(status) else { continue }
                    if status != "completed" { failures.insert(id) }
                    if let text = state["message"]?.nonblankString { reports[id] = text }
                }
            }
        }

        private static func running(in thread: String, rpc: JobRPC) async throws -> Set<String>? {
            var params: Fields = ["threadId": .string(thread)]
            var running = Set<String>(), seen = Set<String>()
            while true {
                let page: JSONValue
                do { page = try await rpc.request("thread/backgroundTerminals/list", params) }
                catch let refusal as JobDoorFailure where refusal.isRefusedRequest { return nil }
                guard let rows = page.objectValue?["data"]?.arrayValue else { throw LostSight(why: .unreadable) }
                for row in rows {
                    guard let id = row.objectValue?["itemId"]?.nonblankString else { throw LostSight(why: .unreadable) }
                    running.insert(id)
                }
                guard let cursor = page.objectValue?["nextCursor"]?.nonblankString else { return running }
                guard seen.insert(cursor).inserted else { throw LostSight(why: .unreadable) }
                params["cursor"] = .string(cursor)
            }
        }

        private static func turn(in thread: String, matching id: String?, created: Double?, excluding inherited: Set<String>,
                                 rpc: JobRPC, full: Bool = false) async throws -> Fields? {
            var params: Fields = ["threadId": .string(thread), "limit": .int(10),
                "sortDirection": .string(id == nil ? "asc" : "desc")]
            if !full { params["itemsView"] = .string("summary") }
            var seen = Set<String>()
            while true {
                let page = try await rpc.request("thread/turns/list", params)
                guard let rows = page.objectValue?["data"]?.arrayValue else { throw LostSight(why: .unreadable) }
                for row in rows {
                    guard let turn = historyTurn(row), let key = SessionStory.identifier(turn["id"]) else { throw LostSight(why: .unreadable) }
                    if let id {
                        if key == id { return turn }
                        continue
                    }
                    if inherited.contains(key) { continue }
                    if let created, let start = turn["startedAt"]?.doubleValue, start < created { continue }
                    return turn
                }
                guard let cursor = page.objectValue?["nextCursor"]?.nonblankString else { return nil }
                guard seen.insert(cursor).inserted else { throw LostSight(why: .unreadable) }
                params["cursor"] = .string(cursor)
            }
        }

        private mutating func collect(in thread: String, turn: String, rpc: JobRPC, work: inout AgentJob.Background) async throws {
            func finished(_ item: Fields) -> Bool {
                guard let status = item["status"]?.stringValue else { return false }
                return ["completed", "failed", "declined"].contains(status)
            }
            func take(_ id: String, _ item: Fields) {
                work.finished(id, kind: .command, command: item["command"]?.nonblankString ?? lines[id], status: item["status"]?.stringValue ?? "unknown",
                              fields: item, output: item["aggregatedOutput"]?.stringValue)
                commands.remove(id)
            }
            for id in commands {
                if let item = await rpc.completion(thread: thread, turn: turn, item: id), finished(item) { take(id, item) }
            }
            guard !commands.isEmpty else { return }
            let running = try await Self.running(in: thread, rpc: rpc)
            let gone = commands.subtracting(running ?? [])
            let unrecorded = running == nil ? "no end recorded; Codex doesn't show here whether it still runs" : "ended, result not recorded"
            guard !gone.isEmpty else { return }
            let saved = try await Self.turn(in: thread, matching: turn, created: nil, excluding: [], rpc: rpc, full: true)
            let items = JSONValue.objectArray(saved?["items"]).filter { $0["type"] == .string("commandExecution") && finished($0) }
            for id in gone {
                let receipt = await rpc.completion(thread: thread, turn: turn, item: id)
                if let receipt, finished(receipt) { take(id, receipt) }
                else { take(id, items.first { $0["id"] == .string(id) } ?? ["status": .string(unrecorded)]) }
            }
        }

        private mutating func inspect(_ id: String, created: Double?, rpc: JobRPC,
                                      work: inout AgentJob.Background, result: inout AgentJobs.SendEnding) async throws {
            let pinned = work.reportingTurns?[id]
            var inherited = Set((work.reportingTurns ?? [:]).values)
            if let called = result.called { inherited.insert(called) }
            guard let turn = try await Self.turn(in: id, matching: pinned, created: created, excluding: inherited, rpc: rpc) else {
                if pinned != nil { throw LostSight(why: .unmatched) }
                return
            }
            guard let key = SessionStory.identifier(turn["id"]), let items = turn["items"]?.arrayValue else { throw LostSight(why: .unreadable) }
            let fields = items.compactMap(\.objectValue)
            guard fields.count == items.count else { throw LostSight(why: .unreadable) }
            work.reporting(key, in: id)
            var next = self
            next.observe(fields.filter { $0["type"] == .string("collabAgentToolCall") })
            guard !next.malformed else { throw LostSight(why: .unreadable) }
            self = next
            let state = savedState(turn)
            if state.watching { return }
            var helper = Children()
            helper.observe(fields.filter { $0["type"] == .string("commandExecution") })
            guard !helper.malformed else { throw LostSight(why: .unreadable) }
            helper.commands.formUnion(work.helperCommands?[id] ?? [])
            helper.commands.subtract(work.findings?.keys.map { $0 } ?? [])
            if !helper.commands.isEmpty {
                if work.helperCommands == nil { work.helperCommands = [:] }
                work.helperCommands?[id] = helper.commands
                try await helper.collect(in: id, turn: key, rpc: rpc, work: &work)
                guard helper.commands.isEmpty else { return }
            }
            work.helperCommands?[id] = nil
            guard case .ended(let end) = state else { throw LostSight(why: .unreadable) }
            open.remove(id)
            resolved.insert(id)
            if end != .completed { failures.insert(id) }
            let text = fields.reversed().lazy.compactMap(finalAnswer).first ?? reports[id]
            let outcome = end == .interrupted ? "interrupted" : failures.contains(id) ? "failed" : "completed"
            if work.findings == nil { work.findings = [:] }
            work.findings?["helper:" + id] = .init(thread: id, name: names[id], outcome: outcome, text: text)
            if let changed = changes(fields).recorded { result.changed = changed.including(result.changed) }
        }

        func joined(_ parent: AgentJobs.SendEnding, thread: String, rpc: JobRPC, job: String, root: URL,
                    watching: Bool = true) async throws -> AgentJobs.SendEnding {
            guard !malformed else { throw LostSight(why: .unreadable) }
            var children = self
            let store = AgentJobStore(dataRoot: root)
            guard let attempt = try store.job(job).attempt else { throw LostSight(why: .unmatched) }
            var work = attempt.background ?? AgentJob.Background()
            for finding in (work.findings ?? [:]).values where finding.failed {
                if let id = finding.thread { children.failures.insert(id) }
            }
            children.open.formUnion(work.pending.filter { $0.value != .command }.keys)
            children.commands.formUnion(work.pending.filter { $0.value == .command }.keys)
            children.commands.subtract(work.findings?.keys.map { $0 } ?? [])
            work.turnEnded()
            var result = parent
            var paths: [String: URL] = [:]
            var created: [String: Double] = [:]
            while children.outstanding {
                try Task.checkCancellation()
                var pending = Dictionary(uniqueKeysWithValues: children.open.map { ($0, AgentJob.Background.Kind.helper) })
                for command in children.commands { pending[command] = .command }
                if pending != work.pending {
                    work.pending = pending
                    if watching { try work.record(job, attempt: attempt.id, store: store) }
                }
                let helpers = children.open, waiting = children.commands
                guard !helpers.contains(thread) else { throw LostSight(why: .ambiguous) }
                let reading = waiting.isEmpty ? helpers : helpers.union([thread])
                let pair = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
                if watching { await rpc.follow(reading, on: pair.continuation) }
                var gap: AgentJob.Sight.Why?
                for id in reading where paths[id] == nil {
                    guard SessionStory.identifier(.string(id)) == id else { throw LostSight(why: .ambiguous) }
                    do {
                        let response = try await rpc.request("thread/read", ["threadId": .string(id), "includeTurns": .bool(false)])
                        guard let child = response.objectValue?["thread"]?.objectValue, child["id"] == .string(id),
                              let path = child["path"]?.nonblankString, path.hasPrefix("/") else { throw LostSight(why: .unreadable) }
                        paths[id] = URL(fileURLWithPath: path)
                        created[id] = child["createdAt"]?.doubleValue
                        children.names[id] = child["agentNickname"]?.nonblankString
                    } catch {
                        try Task.checkCancellation()
                        if !watching { throw error }
                        if await rpc.connectionLost(after: error) { throw error }
                        gap = .unreadable
                    }
                }
                let files = reading.compactMap { paths[$0] }
                let watch = watching && !files.isEmpty ? try AgentJobs.RecordWatch(files, pair: pair) : nil
                defer { watch?.cancel() }
                var events = pair.stream.makeAsyncIterator()
                repeat {
                    for id in reading.sorted() where paths[id] != nil {
                        do {
                            if id == thread {
                                guard let turn = parent.called else { throw LostSight(why: .unmatched) }
                                try await children.collect(in: thread, turn: turn, rpc: rpc, work: &work)
                            } else { try await children.inspect(id, created: created[id], rpc: rpc, work: &work, result: &result) }
                        } catch {
                            try Task.checkCancellation()
                            if !watching { throw error }
                            if await rpc.connectionLost(after: error) { throw error }
                            gap = (error as? LostSight)?.why ?? .unreadable
                        }
                    }
                    if children.open != helpers || children.commands != waiting { break }
                    guard watching else { throw LostSight(why: .unreadable) }
                    if let gap {
                        try await AgentJobs.gap(job, root: root, why: gap)
                    } else {
                        try work.record(job, attempt: attempt.id, store: store)
                        if children.failures.isEmpty, parent.outcome == .finished {
                            try await AgentJobs.turnSaid(parent.answer, model: parent.model, job: job, attempt: attempt.id, root: root)
                        }
                    }
                    guard await events.next() != nil else { throw LostSight(why: .gone) }
                    gap = nil
                } while files.count == reading.count
            }
            work.pending = [:]
            if watching {
                await rpc.follow([], on: nil)
                try work.record(job, attempt: attempt.id, store: store)
            } else {
                result.recovered = (attempt.id, work)
            }
            if !children.failures.isEmpty, parent.outcome == .finished {
                result.outcome = .failed("A Codex helper did not finish successfully.")
                result.partial = true
            }
            return result
        }
    }
}
