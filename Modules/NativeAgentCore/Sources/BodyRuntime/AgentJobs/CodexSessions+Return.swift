import Foundation
import Synchronization
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import DeskCore
import SenseCore
import MindCore
// Blueprint: | `CodexSessions+Return.swift` | Follow one queued send through file changes or live Codex events to its exact turn and ending. |

extension CodexSessions {
    final class FileSignals: Sendable {
        let events = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        private let state = Mutex((scheduled: false, summary: false, changes: 0))
        var changes: Int { state.withLock { $0.changes } }

        func changed() {
            let first = state.withLock { value in
                value.changes += 1
                guard !value.scheduled else { return false }
                value.scheduled = true
                return true
            }
            if first {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(120)) { [self] in
                    state.withLock { $0.scheduled = false }
                    events.continuation.yield()
                }
            }
        }

        func refresh() {
            state.withLock { $0.summary = true }
            events.continuation.yield()
        }

        func takeSummary() -> Bool {
            state.withLock { value in
                defer { value.summary = false }
                return value.summary
            }
        }
    }

    struct ReturnFile: Sendable {
        let signals: FileSignals
        let cancel: @Sendable () -> Void

        init?(_ saved: Fields) {
            guard let path = saved["path"]?.nonblankString else { return nil }
            let signals = FileSignals()
            let watcher = FileChangeWatcher(paths: [URL(fileURLWithPath: path)], observing: nil, noFollow: true,
                onFailure: { _ in
                    signals.refresh()
                    signals.events.continuation.finish()
                }, observed: { _, _ in signals.changed() })
            guard watcher.isArmed else {
                watcher.cancel()
                return nil
            }
            self.signals = signals
            cancel = {
                signals.events.continuation.finish()
                watcher.cancel()
            }
        }

        func observe(_ watch: TurnWatch, approved: AgentACPExecutable, environment: [String: String]) async -> AgentJobs.SendEnding {
            var watch = watch
            do { return try await follow(&watch, approved: approved, environment: environment) ?? watch.lost(.gone) }
            catch { return watch.lost(to: error) }
        }

        private func follow(_ watch: inout TurnWatch, approved: AgentACPExecutable, environment: [String: String]) async throws -> AgentJobs.SendEnding? {
            defer {
                ModuleLog.app("[codex] File watch %@ ended after %ld changes, %ld head and %ld summary reads. Last match %@",
                              watch.job, signals.changes, watch.headReads, watch.summaryReads, watch.lastStatus + (watch.timed ? " timed" : " no end"))
            }
            var events = signals.events.stream.makeAsyncIterator()
            guard await events.next() != nil else { return nil }
            try Task.checkCancellation()
            let reader = try await Connection(approved: approved, environment: environment, proxy: false)
            do {
                repeat {
                    if let ending = try await watch.readRecord(reader.rpc, forceSummary: signals.takeSummary()) {
                        _ = await reader.close()
                        return ending
                    }
                } while await events.next() != nil
                _ = await reader.close()
                return nil
            } catch {
                _ = await reader.close()
                throw error
            }
        }
    }

    static func receivesReturnEvent(_ fields: Fields, thread: String) -> Bool {
        guard let params = fields["params"]?.objectValue, params["threadId"] == .string(thread) else { return false }
        switch fields["method"]?.stringValue {
        case "thread/status/changed", "thread/closed", "thread/archived", "thread/deleted", "turn/completed":
            return fields["id"] == nil
        case "item/tool/requestUserInput", "item/commandExecution/requestApproval", "item/fileChange/requestApproval",
             "item/permissions/requestApproval":
            return params["turnId"] != nil
        case "item/completed": return params["item"]?.objectValue?["type"] == .string("userMessage")
        default: return false
        }
    }

    static func observeReturn(_ initial: TurnWatch, rpc: JobRPC, status: Fields? = nil,
                                      recovering: Bool = false) async -> AgentJobs.SendEnding {
        var watch = initial
        do { return try await observe(&watch, rpc: rpc, status: status, recovering: recovering) ?? watch.lost(.gone) }
        catch { return watch.lost(to: error) }
    }

    private static func observe(_ watch: inout TurnWatch, rpc: JobRPC, status: Fields?, recovering: Bool) async throws -> AgentJobs.SendEnding? {
        if let result = try await watch.read(rpc, recovering: recovering, status: status) { return result }
        for try await event in rpc.inbound {
            try Task.checkCancellation()
            let fields = event.objectValue ?? [:]
            let params = fields["params"]?.objectValue
            let status = params?["status"]?.objectValue
            if let result = try await watch.read(rpc, status: status, event: fields, forceSummary: event == .null) { return result }
            switch fields["method"]?.stringValue {
            case "thread/deleted", "thread/closed", "thread/archived": return nil
            case "thread/status/changed":
                if status?["type"] == .string("notLoaded") || status?["type"] == .string("systemError") { return nil }
            default: break
            }
        }
        return nil
    }

    struct TurnWatch: Sendable {
        let job: String
        let root: URL
        let thread: String
        let client: String
        let after: String?
        let sent: Date?
        let fileOnly: Bool
        var queue: AgentJob.CodexQueue?
        var matched: String?
        var arrived: Date?
        var looked: [String: String] = [:]
        var request: JobPermissionRequest?
        var head: String?
        var unconfirmed = false
        var headReads = 0
        var summaryReads = 0
        var lastStatus = "unmatched"
        var timed = false
        var evidence = TurnEvidence()
        var seen: Date?
        var watching = true

        func lost(_ why: AgentJob.Sight.Why) -> AgentJobs.SendEnding { .lost(Task.isCancelled ? nil : why, said: evidence.words, seen: seen) }

        func lost(to error: any Error) -> AgentJobs.SendEnding { .lost(to: error, said: evidence.words, seen: seen) }

        func listen(_ source: Source, rpc: JobRPC, file: ReturnFile?) async {
            let due = matched == nil && queue?.review == nil ? queue?.pickupBy : nil
            if let file {
                await AgentJobFlights.shared.observeCodex(job, source: source, pickupBy: due) { file.signals.refresh() }
            } else {
                await AgentJobFlights.shared.observeCodex(job, source: source, pickupBy: due) { rpc.requestTurnObservation() }
            }
        }

        mutating func readRecord(_ rpc: JobRPC, forceSummary: Bool = false) async throws -> AgentJobs.SendEnding? {
            do { return try await read(rpc, recovering: head == nil, forceSummary: forceSummary) }
            catch {
                try Task.checkCancellation()
                if await rpc.connectionLost(after: error) { throw error }
                try await AgentJobs.gap(job, root: root, why: (error as? LostSight)?.why ?? .unreadable, seen: seen)
                head = nil
                return nil
            }
        }

        mutating func read(_ rpc: JobRPC, recovering: Bool = false, status: Fields? = nil,
                           event: Fields = [:], forceSummary: Bool = false) async throws -> AgentJobs.SendEnding? {
            guard let result = try await readTurn(rpc, recovering: recovering, status: status, event: event, forceSummary: forceSummary) else { return nil }
            return try await evidence.children.joined(result, thread: thread, rpc: rpc, job: job, root: root, watching: watching)
        }

        private mutating func readTurn(_ rpc: JobRPC, recovering: Bool, status: Fields?, event: Fields, forceSummary: Bool) async throws -> AgentJobs.SendEnding? {
            let ended = event["params"]?.objectValue?["turn"]?.objectValue
            let stopped = event["method"] == .string("turn/completed") && ended?["status"] == .string("interrupted")
                ? SessionStory.identifier(ended?["id"]) : nil
            if let matched, stopped == matched {
                evidence.observe(JSONValue.objectArray(ended?["items"]))
                return evidence.ending(.interrupted, turn: matched)
            }
            if !forceSummary, ended == nil, let matched, head == matched {
                headReads += 1
                if let current = try await CodexSessions.latest(thread, rpc: rpc),
                   current["id"] == .string(matched), CodexSessions.savedState(current).watching {
                    return try await observe(current, id: matched, items: [], status: status, event: event, rpc)
                }
            }
            var params: Fields = ["threadId": .string(thread), "limit": .int(1),
                "sortDirection": .string("desc"), "itemsView": .string("summary")]
            var cursors = Set<String>()
            let previous = forceSummary && matched == nil ? nil : head
            var newest: String?
            var match: (Fields, String, [Fields])?
            while true {
                summaryReads += 1
                let page = try await rpc.request("thread/turns/list", params)
                guard let rows = page.objectValue?["data"]?.arrayValue else { throw JobDoorFailure("Unreadable Codex turns.") }
                var reached = false
                for row in rows {
                    guard let turn = CodexSessions.historyTurn(row), let id = SessionStory.identifier(turn["id"]), let items = turn["items"]?.arrayValue else {
                        throw JobDoorFailure("Incomplete Codex turn.")
                    }
                    if newest == nil { newest = id }
                    let events = items.compactMap(\.objectValue)
                    let ours = if let matched { matched == id } else if CodexSessions.sent(client, in: events) { true } else { try await landed(in: id, rpc) }
                    if ours {
                        guard events.count == items.count else { throw LostSight(why: .unreadable) }
                        guard match == nil else { throw LostSight(why: .ambiguous) }
                        match = (turn, id, events)
                    }
                    if id == previous || id == matched ?? after { reached = true; break }
                }
                let older = page.objectValue?["nextCursor"]?.nonblankString
                if let (turn, id, items) = match, reached || older == nil {
                    if watching, stopped == id {
                        try await AgentJobs.liveProgress(job, root: root, turn: id, waiting: nil)
                        evidence.observe(items)
                        evidence.observe(JSONValue.objectArray(ended?["items"]))
                        return evidence.ending(.interrupted, turn: id)
                    }
                    if ended?["id"] == .string(id) { evidence.children.observe(JSONValue.objectArray(ended?["items"])) }
                    return try await observe(turn, id: id, items: items, status: id == newest ? status : nil, event: event, rpc)
                }
                if watching, matched == nil, match == nil, cursors.isEmpty {
                    let due = queue?.review == nil && queue?.pickupBy.map { $0 <= Date() } == true
                    if previous == nil || due {
                        let pending: String?
                        do { pending = try await CodexSessions.pending(client, thread: thread, rpc: rpc) }
                        catch where !due { pending = nil }
                        try Task.checkCancellation()
                        if recovering, let pending, queue == nil || queue?.id == pending {
                            try await AgentJobs.liveProgress(job, root: root, waiting: nil)
                        }
                        if due, let expected = queue?.id {
                            let review: AgentJob.CodexQueue.Review = pending == expected ? .pending : .unconfirmed
                            queue?.review = review
                            await AgentJobFlights.shared.pickedUp(job, root: root)
                            try await AgentJobs.recordPickup(job, root: root, expected: expected, review: review)
                        }
                        if let pending {
                            if queue == nil {
                                let confirmed = AgentJob.CodexQueue(id: pending, fileOnly: fileOnly, pickupBy: nil)
                                queue = confirmed
                                try AgentJobStore(dataRoot: root).update(job) {
                                    guard !$0.state.isTerminal, $0.codexTurn == nil else { return }
                                    $0.codexQueue = confirmed
                                    $0.say(.note, nil)
                                }
                            }
                            head = newest
                            return nil
                        }
                    }
                }
                guard !reached, let next = older else {
                    guard matched == nil else { throw LostSight(why: .unmatched) }
                    if recovering && watching {
                        try await AgentJobs.gap(job, root: root, why: .unmatched, seen: seen)
                    }
                    head = newest
                    return nil
                }
                guard cursors.insert(next).inserted else { throw JobDoorFailure("Codex repeated a turn cursor.") }
                params["cursor"] = .string(next)
                params["limit"] = .int(10)
            }
        }

        private mutating func landed(in turn: String, _ rpc: JobRPC) async throws -> Bool {
            var params: Fields = ["threadId": .string(thread), "turnId": .string(turn), "limit": .int(20), "sortDirection": .string("desc"),
                "deferImages": .bool(true), "deferOutput": .object(["commandExecution": .bool(true), "mcpToolCall": .bool(true)])]
            let known = looked[turn]
            var newest: String?, cursors = Set<String>()
            defer { looked[turn] = newest ?? known }
            while true {
                let page: JSONValue
                do { page = try await rpc.request("thread/items/list", params) }
                catch let refusal as JobDoorFailure where refusal.isRefusedRequest { return false }
                guard let rows = page.objectValue?["data"]?.arrayValue else { throw JobDoorFailure("Unreadable Codex items.") }
                for row in rows.compactMap(\.objectValue) {
                    guard let item = row["item"]?.objectValue, let id = item["id"]?.nonblankString else { throw JobDoorFailure("Incomplete Codex item.") }
                    if newest == nil { newest = id }
                    if CodexSessions.sent(client, in: [item]) {
                        arrived = row["startedAtMs"]?.doubleValue.map { Date(timeIntervalSince1970: $0 / 1_000) }
                        return true
                    }
                    if id == known { return false }
                    if let sent, let at = row["startedAtMs"]?.doubleValue, at / 1_000 < sent.timeIntervalSince1970 - 60 { return false }
                }
                guard let next = page.objectValue?["nextCursor"]?.nonblankString else { return false }
                guard cursors.insert(next).inserted else { throw JobDoorFailure("Codex repeated an item cursor.") }
                params["cursor"] = .string(next)
            }
        }

        private mutating func observe(_ turn: Fields, id: String, items: [Fields], status: Fields?, event: Fields, _ rpc: JobRPC) async throws -> AgentJobs.SendEnding? {
            let state = CodexSessions.savedState(turn)
            let open = state.watching
            lastStatus = turn["status"]?.stringValue ?? "unknown"
            seen = Date()
            evidence.observe(items)
            timed = turn["completedAt"]?.exactIntegerValue != nil
            let interrupted = state == .interruptRequested
            let waiting = open ? decision(turn: id, status: status, event: event) : nil
            if arrived == nil, head == nil || matched != id {
                let started = turn["startedAt"]?.doubleValue.map(Date.init(timeIntervalSince1970:))
                if let started, sent.map({ started > $0.addingTimeInterval(-1) }) != false { arrived = started }
                else { _ = try? await landed(in: id, rpc) }
            }
            if watching, head == nil || matched != id || waiting != request || interrupted != unconfirmed {
                if matched == nil, queue?.pickupBy != nil { await AgentJobFlights.shared.pickedUp(job, root: root) }
                try await AgentJobs.liveProgress(job, root: root, turn: id, arrived: arrived, waiting: waiting, stopUnconfirmed: interrupted)
                request = waiting
                unconfirmed = interrupted
            }
            matched = id
            head = id
            switch state {
            case .running, .interruptRequested: return nil
            case .ended(let end): return evidence.ending(end, turn: id)
            case .incomplete: throw JobDoorFailure("Incomplete Codex turn ending.")
            case .unknown: throw JobDoorFailure("Unrecognized Codex turn ending.")
            }
        }

        private func decision(turn: String, status: Fields?, event: Fields) -> JobPermissionRequest? {
            if let params = event["params"]?.objectValue, params["turnId"] == .string(turn),
               let method = event["method"]?.stringValue, method.hasSuffix("/requestApproval") || method == "item/tool/requestUserInput" {
                let questions = params["questions"]?.arrayValue?.compactMap { $0.objectValue?["question"]?.nonblankString }
                let title = method.hasSuffix("/requestApproval") ? "Waiting for approval in Codex." : "Waiting for input in Codex."
                let requestID = event["id"]?.stringValue ?? event["id"]?.exactIntegerValue.map { String($0) }
                let key = params["itemId"]?.nonblankString ?? requestID ?? turn
                let subject = questions.flatMap { try? ProviderToolResultPage.redactedText($0.joined(separator: "\n")) }.map { String($0.prefix(800)) }
                let generic = request.flatMap { $0.title == title && $0.id.hasPrefix("status-") && (subject ?? "").isEmpty ? $0.id : nil }
                return .init(id: generic ?? SHA256Hex.of(utf8: turn + ":" + key), title: title, subject: subject, theirs: [.subject])
            }
            guard let status, status["type"] == .string("active"), let flags = status["activeFlags"]?.arrayValue else { return request }
            let approval = flags.contains(.string("waitingOnApproval"))
            guard approval || flags.contains(.string("waitingOnUserInput")) else { return nil }
            let title = approval ? "Waiting for approval in Codex." : "Waiting for input in Codex."
            if request?.title == title { return request }
            return .init(id: "status-" + UUID().uuidString.lowercased(), title: title, subject: nil, theirs: [])
        }
    }
}
