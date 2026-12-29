import Darwin
import Dispatch
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ClaudeSessions+Reading.swift` | Find a session's transcript by its ID, read its rows from the end, watch from a saved boundary, and prove what followed one exact message, distinguishing matched relay activity from verified endings |

extension ClaudeSessions {
    struct Sources: Sendable {
        let home: URL
        let root: URL
        let turn: Turn

        @concurrent func address(_ session: Inbox) async throws -> String {
            try inboxState(session).address
        }

        private func inboxState(_ session: Inbox) throws -> (address: String, status: String?) {
            let registry = home.appendingPathComponent(".claude/sessions", isDirectory: true)
            let handle = try open(registry.appendingPathComponent("\(session.pid).json"))
            defer { try? handle.close() }
            guard let bytes = try handle.read(upToCount: 128 * 1024 + 1), bytes.count <= 128 * 1024,
                  let row = try JSONValue.parse(bytes).objectValue,
                  row["pid"]?.exactIntegerValue == session.pid, SessionStory.identifier(row["sessionId"]) == session.id,
                  row["cwd"] == .string(session.cwd), ClaudeSessions.milliseconds(row["startedAt"]) == session.startedAt,
                  let path = row["messagingSocketPath"]?.stringValue, path.hasPrefix("/"),
                  path.rangeOfCharacter(from: .newlines.union(.controlCharacters)) == nil else {
                throw JobDoorFailure("Claude Code's inbox could not be tied to the discovered session.")
            }
            return ("uds:" + path, row["status"]?.stringValue)
        }

        static let maxRow = 24 * 1024 * 1024
        private static let rowWindow = UInt64(maxRow + 64 * 1024)

        struct TranscriptBoundary: Codable, Sendable, Equatable {
            let inbox: Inbox
            let addressDigest: String
            let bodyDigest: String
            let marker: String
            let offset: UInt64
            let device: dev_t
            let inode: ino_t
        }

        @concurrent func lastRow(_ session: Inbox, relay: Relay) async throws -> TranscriptBoundary {
            let path = try transcript(session.id)
            let handle = try open(path)
            defer { try? handle.close() }
            var identity = stat()
            guard unsafe fstat(handle.fileDescriptor, &identity) == 0 else {
                throw JobDoorFailure("The Claude Code transcript identity could not be read. Nothing was sent.")
            }
            let size = try handle.seekToEnd()
            return try TranscriptBoundary(inbox: session, addressDigest: SHA256Hex.of(utf8: relay.address),
                bodyDigest: SHA256Hex.of(utf8: relay.body), marker: Self.marker(handle, at: size), offset: size,
                device: identity.st_dev, inode: identity.st_ino)
        }

        private static func marker(_ handle: FileHandle, at size: UInt64) throws -> String {
            if size == 0 { return "start" }
            var last: String?
            try handle.seek(toOffset: size - 1)
            guard try handle.read(upToCount: 1) == Data([10]) else {
                throw JobDoorFailure("The Claude Code transcript has an unfinished boundary row. Nothing was sent.")
            }
            _ = try Self.scan(handle, before: size, budget: Self.rowWindow) { bytes, _ in
                guard let bytes, let row = try? JSONValue.parse(bytes).objectValue,
                      let type = row["type"]?.nonblankString else { return false }
                last = SessionStory.identifier(row["uuid"])
                return row["uuid"] == nil && type != "user" && type != "assistant"
            }
            guard let last else { throw JobDoorFailure("The loaded session has no checked transcript boundary. Nothing was sent.") }
            return last
        }

        struct ReturnWatch: Sendable {
            enum Event: Sendable { case changed, closed, lostSource }
            let events: AsyncStream<Event>
            let cancel: @Sendable () -> Void
        }

        func watchReturn(_ session: Inbox, recovering: Bool = false) throws -> ReturnWatch {
            guard let pid = Int32(exactly: session.pid), recovering || kill(pid, 0) == 0 else {
                throw JobRefusal("The Claude Code session closed before it could be watched. Nothing was sent.")
            }
            let events = AsyncStream<ReturnWatch.Event>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let path = try transcript(session.id)
            let registry = home.appendingPathComponent(".claude/sessions/\(session.pid).json")
            let watcher = FileChangeWatcher(paths: recovering ? [path] : [path, registry], observing: nil, noFollow: true, onFailure: { _ in
                events.continuation.yield(.lostSource)
                events.continuation.finish()
            }, observed: { _, _ in events.continuation.yield(.changed) })
            guard watcher.isArmed else {
                watcher.cancel()
                throw JobRefusal("The Claude Code transcript could not be watched. Nothing was sent.")
            }
            if recovering {
                return ReturnWatch(events: events.stream) {
                    events.continuation.finish()
                    watcher.cancel()
                }
            }
            let exit = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global(qos: .utility))
            exit.setEventHandler {
                events.continuation.yield(.closed)
            }
            exit.resume()
            return ReturnWatch(events: events.stream) {
                events.continuation.finish()
                exit.cancel()
                watcher.cancel()
            }
        }

        struct PeerOpener {
            let queued: Bool
            let origin: Fields
            private let recorded: JSONValue?

            init?(_ row: Fields) {
                guard row["isSidechain"] != .bool(true), row["isCompactSummary"] != .bool(true) else { return nil }
                let source: Fields
                switch row["type"]?.stringValue {
                case "attachment":
                    guard let attachment = row["attachment"]?.objectValue, attachment["type"] == .string("queued_command") else { return nil }
                    source = attachment
                    queued = true
                case "user":
                    guard row["message"]?.objectValue?["role"] == .string("user") else { return nil }
                    source = row
                    queued = false
                default: return nil
                }
                guard let peer = source["origin"]?.objectValue, peer["kind"] == .string("peer") else { return nil }
                origin = peer
                recorded = peer["msg_id"] ?? row["msg_id"]
            }

            var message: String? { SessionStory.identifier(recorded) }
            var body: String? { origin["body"]?.stringValue }
            var relay: String? {
                guard let name = origin["name"]?.stringValue, name.hasPrefix(CLI.relayNamePrefix) else { return nil }
                return String(name.dropFirst(CLI.relayNamePrefix.count))
            }

            func matches(message: String?, relay: String, boundary: TranscriptBoundary) -> Bool {
                if let message, let recorded, recorded != .null { return self.message == message }
                guard self.relay == relay, let body else { return false }
                return SHA256Hex.of(utf8: body) == boundary.bodyDigest
            }
        }

        @concurrent func arrival(from boundary: TranscriptBoundary, message: String?, relay: String) async throws -> (at: Date, message: String?)? {
            var cursor = boundary.offset
            var found: (Date, String?)?
            _ = try scanNewRows(transcript(boundary.inbox.id), boundary: boundary, checkMarker: true, from: &cursor) { row in
                guard let peer = PeerOpener(row), peer.matches(message: message, relay: relay, boundary: boundary) else { return true }
                found = (Self.arrived(row), peer.message)
                return false
            }
            return found
        }

        func observedSend(_ saved: AgentJob) async -> AgentJob {
            guard turn.doorPreview == nil, saved.awaitsRelayReceipt, saved.attempt?.stop == nil,
                  case .claude(_, let boundary?)? = saved.send, let relay = saved.transcriptRelay,
                  (try? DataRootLife.isCurrent(saved.lifeID, in: root)) == true else { return saved }
            let store = AgentJobStore(dataRoot: root)
            if saved.messageStanding?.heard != true,
               let match = try? await arrival(from: boundary, message: saved.attempt?.called, relay: relay) {
                do {
                    try store.update(saved.id) {
                        guard $0.send == saved.send, $0.transcriptRelay == relay else { return }
                        $0.relayReceived(relay, message: match.message, at: match.at, watching: false)
                    }
                } catch { AgentJobs.unkept(saved.id, "keep the Claude receipt", error) }
            }
            let current = (try? store.job(saved.id)) ?? saved
            guard current.transcriptRelay == relay else { return saved }
            if current.messageStanding?.heard == true, current.attempt?.sight != nil, current.state == .working, current.attempt?.stop == nil {
                await AgentJobs.watchSend(current, root: root, close: {}) {
                    try await AgentJobs.observe(current, watching: true, dataRoot: self.root)
                }
            }
            return current
        }

        private static func arrived(_ row: Fields) -> Date {
            guard let stamp = row["timestamp"]?.stringValue,
                  let at = NativeTimestampFormat.parseISO8601FractionalFirst(stamp) else { return Date() }
            return at
        }

        @concurrent func finishedReply(job: String, watch: ReturnWatch?, from boundary: TranscriptBoundary, message: String?,
                                       relay: String) async throws -> AgentJobs.SendEnding {
            let session = boundary.inbox
            let path = try transcript(session.id)
            var cursor = boundary.offset
            var matched = false
            var answering = false
            var changed = SessionStory.Changed()
            var queuedMatch = false
            var said: [String] = []
            var seen: Date?
            var prior: (id: String, text: String)?
            var endingID: String?
            var tool: (id: String, request: JobPermissionRequest)?
            var lastTool: String?
            var reporting: String?
            var assistant: String?
            var turnSaid: String?
            var closing: String?
            let store = AgentJobStore(dataRoot: root)
            let saved = try store.job(job)
            guard saved.transcriptRelay == relay, let attempt = saved.attempt else { throw LostSight(why: .unmatched) }
            var tasks = Tasks(attempt.background, addressed: attempt.relay != nil)
            var announced = saved.request
            var events = watch?.events.makeAsyncIterator()
            var event: ReturnWatch.Event = .changed
            var firstRead = true
            func partial() -> String? { said.isEmpty ? nil : said.joined(separator: "\n\n") }
            func lost(_ why: AgentJob.Sight.Why?, _ detail: String? = nil) -> AgentJobs.SendEnding {
                .lost(Task.isCancelled ? nil : why, said: partial(), seen: seen, detail)
            }
            while true {
                var reply: AgentJobs.SendEnding?
                let more: Bool
                let previous = cursor
                do { more = try scanNewRows(path, boundary: boundary, checkMarker: firstRead, from: &cursor) { row in
                    guard row["isSidechain"] != .bool(true), row["isCompactSummary"] != .bool(true) else { return true }
                    let role = row["type"]?.stringValue
                    if !matched {
                        guard let peer = PeerOpener(row), peer.matches(message: message, relay: relay, boundary: boundary) else { return true }
                        let arrived = Self.arrived(row)
                        let updated = try store.update(job) {
                            guard $0.transcriptRelay == relay, $0.attempt?.id == attempt.id else { throw LostSight(why: .unmatched) }
                            $0.relayReceived(relay, message: peer.message, at: arrived, watching: watch != nil)
                        }
                        if updated.follows != nil { AgentJobs.follow(job, store: store, dataRoot: root) }
                        matched = true
                        queuedMatch = peer.queued
                        seen = Date()
                        return true
                    }
                    if queuedMatch, let peer = PeerOpener(row), !peer.queued,
                       peer.matches(message: message, relay: relay, boundary: boundary) {
                        queuedMatch = false
                        return true
                    }
                    let origin = row["origin"]?.objectValue
                    let contents = row["message"]?.objectValue
                    let before = tasks.work
                    let notified = tasks.observe(row)
                    if before != tasks.work, watch != nil { try tasks.work.record(job, attempt: attempt.id, store: store) }
                    if notified {
                        turnSaid = nil
                        prior = nil
                        endingID = nil
                        tool = nil
                        lastTool = nil
                        return true
                    }
                    if tasks.between {
                        if turnSaid == nil, let closing, contents?["id"] == .string(closing),
                           let words = Self.words(contents?["content"])?.trimmedNonEmpty {
                            turnSaid = words
                            said.append(words)
                        }
                        return true
                    }
                    func lostSight(at cause: String, _ why: AgentJob.Sight.Why) -> AgentJobs.SendEnding {
                        let source = queuedMatch ? "queued" : "incoming"
                        return lost(why, "Matched the \(source) Claude Code relay, then reached \(cause) before a verified ending. " + AgentJobs.lostSight(why))
                    }
                    if endingID != nil, role == "user" || role == "system" {
                        reply = AgentJobs.SendEnding(.finished)
                        return false
                    }
                    if role == "user" {
                        if row["isMeta"] == .bool(true), origin?["kind"] != .string("peer") { return true }
                        if tasks.work.pending.isEmpty, origin?["kind"] != .string("peer"), let text = Self.words(contents?["content"]),
                           ["[Request interrupted by user]", "[Request interrupted by user for tool use]"].contains(text) {
                            reply = AgentJobs.SendEnding(.stopped("The Claude Code turn was interrupted."), answer: partial())
                            return false
                        }
                        guard origin?["kind"] != .string("peer"), let blocks = contents?["content"]?.arrayValue, !blocks.isEmpty,
                              blocks.allSatisfy({ $0.objectValue?["type"] == .string("tool_result") }) else {
                            reply = lostSight(at: "another prompt or user event", .ambiguous)
                            return false
                        }
                        changed.claude(row, folder: session.cwd)
                        for block in blocks {
                            guard let id = block.objectValue?["tool_use_id"]?.nonblankString else { continue }
                            if tool?.id == id { tool = nil }
                            if lastTool == id { lastTool = nil }
                            if reporting == id, try store.job(job).attempt?.relay?.reported != nil {
                                reply = AgentJobs.SendEnding(.finished)
                                return false
                            }
                        }
                        return true
                    }
                    if role == "system", row["subtype"] == .string("turn_duration") {
                        if !tasks.work.pending.isEmpty {
                            _ = tasks.endedTurn()
                            if watch != nil { try tasks.work.record(job, attempt: attempt.id, store: store) }
                            return true
                        }
                        reply = lostSight(at: "the turn duration marker", .unreadable)
                        return false
                    }
                    guard row["isMeta"] != .bool(true), role == "assistant",
                          let contents, contents["role"] == .string("assistant") else { return true }
                    if !answering {
                        try store.update(job) {
                            guard $0.transcriptRelay == relay else { throw LostSight(why: .unmatched) }
                            $0.relayReceived(relay, message: nil, at: Date(), answering: true, watching: watch != nil)
                        }
                        answering = true
                    }
                    let words = Self.words(contents["content"]).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
                    let id = contents["id"]?.nonblankString
                    assistant = id ?? row["uuid"]?.nonblankString
                    if let endingID {
                        if id != endingID || words != nil {
                            reply = AgentJobs.SendEnding(.finished, answer: id == endingID ? words : nil)
                            return false
                        }
                        return true
                    }
                    let blocks = contents["content"]?.arrayValue?.compactMap(\.objectValue) ?? []
                    if contents["stop_reason"] == .string("end_turn") {
                        let done = tasks.endedTurn()
                        if watch != nil { try tasks.work.record(job, attempt: attempt.id, store: store) }
                        if !done {
                            if watch != nil, try store.job(job).attempt?.relay?.reported != nil {
                                reply = AgentJobs.SendEnding(.finished, answer: words)
                                return false
                            }
                            turnSaid = words ?? (prior?.id == id ? prior?.text : nil)
                            closing = id
                            if let words { said.append(words) }
                            prior = nil
                            tool = nil
                            lastTool = nil
                            assistant = nil
                            return true
                        }
                        if let text = words ?? (prior?.id == id ? prior?.text : nil) {
                            reply = AgentJobs.SendEnding(.finished, answer: text)
                            return false
                        }
                        guard let id else { reply = AgentJobs.SendEnding(.finished); return false }
                        endingID = id
                        return true
                    }
                    for block in blocks where block["type"] == .string("tool_use") {
                        guard let key = block["id"]?.nonblankString else { continue }
                        lastTool = key
                        if let report = attempt.relay?.report, block["input"]?.objectValue?["reply_to"] == .string(report) { reporting = key }
                        let name = block["name"]?.stringValue
                        guard name == "AskUserQuestion" || name == "ExitPlanMode" else { continue }
                        let questions = block["input"]?.objectValue?["questions"]?.arrayValue?.compactMap { $0.objectValue?["question"]?.nonblankString }
                        let text = questions.flatMap { try? ProviderToolResultPage.redactedText($0.joined(separator: "\n")) }
                        tool = (key, .init(id: SHA256Hex.of(utf8: key),
                            title: name == "ExitPlanMode" ? "Waiting for plan approval in Claude Code." : "Waiting for input in Claude Code.",
                            subject: text.map { String($0.prefix(800)) }, theirs: [.subject]))
                    }
                    if let words { said.append(words) }
                    if let id, let words { prior = (id, words) }
                    return true
                } } catch {
                    guard !Task.isCancelled, watch != nil else { return lost(.unreadable) }
                    try await AgentJobs.gap(job, root: root, why: .unreadable, seen: seen)
                    guard let next = await events?.next() else { return lost(.unreadable) }
                    event = next
                    continue
                }
                firstRead = false
                if matched, cursor > previous { seen = Date() }
                if var reply {
                    if case .unknown = reply.outcome { return reply }
                    if watch == nil { reply.recovered = (attempt.id, tasks.work) }
                    reply.changed = changed.recorded
                    return reply
                }
                if more { continue }
                if watch != nil, let turnSaid { try await AgentJobs.turnSaid(turnSaid, job: job, attempt: attempt.id, root: root) }
                if endingID != nil {
                    var ending = AgentJobs.SendEnding(.finished, changed: changed.recorded)
                    if watch == nil { ending.recovered = (attempt.id, tasks.work) }
                    return ending
                }
                if case .lostSource = event { return lost(.unreadable) }
                guard watch != nil else { return lost(matched ? .unreadable : .unmatched) }
                let current = try? inboxState(session)
                if current.map({ SHA256Hex.of(utf8: $0.address) }) != boundary.addressDigest {
                    try await AgentJobs.gap(job, root: root, why: matched ? .gone : .unmatched, seen: seen)
                } else if matched {
                    var waiting = tool?.request
                    if waiting == nil, current?.status == "waiting", let lastTool = lastTool ?? assistant {
                        waiting = .init(id: SHA256Hex.of(utf8: lastTool), title: "Waiting for input in Claude Code.", subject: nil, theirs: [])
                    }
                    if waiting != announced {
                        try await AgentJobs.liveProgress(job, root: root, waiting: waiting)
                        announced = waiting
                    }
                }
                guard let next = await events?.next() else { return lost(.gone) }
                event = next
            }
        }

        enum Earlier: Sendable {
            case finished(text: String, model: String?)
            case interrupted
            case open(String, AgentJob.Sight.Why)
        }

        @concurrent func lastMarker(_ id: String) async throws -> String {
            let file = try open(transcript(id))
            defer { try? file.close() }
            return try Self.marker(file, at: file.seekToEnd())
        }

        @concurrent func earlier(_ attempt: AgentJob.Attempt, session id: String, job: String? = nil) async throws -> Earlier {
            guard let digest = attempt.digest, let after = attempt.after else { return .open("What it was sent after was not saved.", .unmatched) }
            let file = try open(transcript(id))
            defer { try? file.close() }
            var reached = false
            var rows: [Data] = []
            var found = false
            let read = try Self.scan(file, before: file.seekToEnd(), budget: UInt64(Self.maxRow)) { bytes, _ in
                guard let bytes, let row = try? JSONValue.parse(bytes).objectValue else { throw LostSight(why: .unreadable) }
                if after != "start", row["uuid"] == .string(after) { reached = true; return false }
                guard row["isSidechain"] != .bool(true), row["isCompactSummary"] != .bool(true) else { return true }
                if row["type"] == .string("user"), row["isMeta"] != .bool(true),
                   let words = Self.words(row["message"]?.objectValue?["content"]), SHA256Hex.of(utf8: words) == digest {
                    guard !found else { throw LostSight(why: .ambiguous) }
                    found = true
                }
                if !found { rows.append(bytes) }
                return true
            }
            guard reached || (after == "start" && !read.stopped && read.before == 0), found else {
                return .open("Its message or the row it followed is missing.", .unmatched)
            }
            var tasks = Tasks(attempt.background, addressed: attempt.relay != nil)
            var prior: (id: String, text: String)?
            var turnSaid: String?
            for bytes in rows.reversed() {
                guard let row = try JSONValue.parse(bytes).objectValue else { throw LostSight(why: .unreadable) }
                if tasks.observe(row) { prior = nil; turnSaid = nil; continue }
                if tasks.between { continue }
                if row["type"] == .string("system"), row["subtype"] == .string("turn_duration"), !tasks.work.pending.isEmpty {
                    _ = tasks.endedTurn()
                    continue
                }
                let contents = row["message"]?.objectValue
                if row["type"] == .string("user"), row["isMeta"] != .bool(true), let words = Self.words(contents?["content"]) {
                    if words.hasPrefix("[Request interrupted by user"), tasks.work.pending.isEmpty { return .interrupted }
                    return .open("Another prompt followed it.", .ambiguous)
                }
                guard row["type"] == .string("assistant"), let contents else { continue }
                let part = contents["id"]?.nonblankString
                let text = Self.words(contents["content"]).flatMap { $0.isEmpty ? nil : $0 }
                if contents["stop_reason"] == .string("end_turn") {
                    guard let answer = text ?? (prior?.id == part ? prior?.text : nil) else { continue }
                    guard tasks.endedTurn() else { turnSaid = answer; continue }
                    if let job { try tasks.work.record(job, attempt: attempt.id, store: AgentJobStore(dataRoot: root)) }
                    return .finished(text: answer, model: contents["model"]?.stringValue)
                }
                if let part, let text { prior = (part, text) }
            }
            if let job, tasks.work.outstanding {
                try tasks.work.record(job, attempt: attempt.id, store: AgentJobStore(dataRoot: root))
                try await AgentJobs.turnSaid(turnSaid, job: job, attempt: attempt.id, root: root)
            }
            return .open("Its work has no saved ending.", .unreadable)
        }

        static func verify(_ file: FileHandle, boundary: TranscriptBoundary, checkMarker: Bool) throws {
            var identity = stat()
            guard unsafe fstat(file.fileDescriptor, &identity) == 0, identity.st_dev == boundary.device,
                  identity.st_ino == boundary.inode else {
                throw JobDoorFailure("The Claude Code transcript was replaced during the return watch.")
            }
            if checkMarker, try Self.marker(file, at: boundary.offset) != boundary.marker {
                throw JobDoorFailure("The Claude Code transcript boundary changed.")
            }
        }

        private func scanNewRows(_ path: URL, boundary: TranscriptBoundary, checkMarker: Bool, from offset: inout UInt64,
                                 visit: (Fields) throws -> Bool) throws -> Bool {
            let file = try open(path)
            defer { try? file.close() }
            try Self.verify(file, boundary: boundary, checkMarker: checkMarker)
            let size = try file.seekToEnd()
            guard size >= offset else { throw JobDoorFailure("The Claude Code transcript shortened before the checked boundary.") }
            let startOffset = offset
            let end = offset + min(size - offset, UInt64(Self.maxRow))
            try file.seek(toOffset: offset)
            var position = offset
            var row = Data()
            while position < end || (offset == startOffset && position < size) {
                try Task.checkCancellation()
                let count = Int(min(size - position, 64 * 1024))
                guard let bytes = try file.read(upToCount: count), bytes.count == count else {
                    throw JobDoorFailure("The Claude Code transcript shortened during the read.")
                }
                var start = bytes.startIndex
                while let delimiter = bytes[start...].firstIndex(of: 10) {
                    row.append(bytes[start..<delimiter])
                    guard let fields = try? JSONValue.parse(row).objectValue, fields["type"]?.nonblankString != nil else {
                        throw JobDoorFailure("An unreadable Claude Code transcript row interrupted the return watch.")
                    }
                    if try !visit(fields) { return false }
                    offset = position + UInt64(delimiter + 1)
                    start = delimiter + 1
                    row = Data()
                }
                row.append(bytes[start...])
                position += UInt64(count)
            }
            guard position == size else { return true }
            return try offset > startOffset && file.seekToEnd() > size
        }

        struct Evidence {
            var found = false
            var answered = false
            var skipped = 0
            var unavailableRelays = 0
            var anchor: UInt64?
            var complete: Bool { found && skipped == 0 && unavailableRelays == 0 }

            func tell(_ entry: inout ClaudeSession) {
                entry.afterFound = found
                entry.answered = found && (answered || complete) ? answered : nil
                if !found { entry.detail = "The after marker was not found in the checked transcript window." }
                if unavailableRelays > 0 { entry.unavailableRelayEvidence = unavailableRelays }
            }
        }

        func evidence(_ file: FileHandle, size: UInt64, session id: String, after: JSONValue) throws -> Evidence {
            let anchor = SessionStory.identifier(after)
            guard anchor != nil || after == .string("start") else {
                throw JobRefusal("Use a row UUID, message ID, or the after value from claude.send.")
            }
            var evidence = Evidence()
            var checkedRelays = 0
            let scanned = try Self.scan(file, before: size, budget: UInt64(Self.maxRow)) { bytes, offset in
                guard let bytes, let row = try? JSONValue.parse(bytes).objectValue else {
                    evidence.skipped += 1
                    return true
                }
                if let anchor {
                    do {
                        let peer = PeerOpener(row)
                        if try SessionStory.identifier(row["uuid"]) == anchor || peer?.message == anchor
                            || (peer?.message == nil && matchesRelay(peer, session: id, message: anchor, checked: &checkedRelays)) {
                            evidence.found = true
                            evidence.anchor = offset
                            return false
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        evidence.unavailableRelays += 1
                    }
                }
                guard row["isMeta"] != .bool(true), row["isSidechain"] != .bool(true), row["type"] == .string("assistant"),
                      let message = row["message"]?.objectValue, message["role"] == .string("assistant") else { return true }
                evidence.answered = evidence.answered || message["stop_reason"] == .string("end_turn")
                return true
            }
            if anchor == nil { evidence.found = scanned.before == 0 }
            return evidence
        }

        private func matchesRelay(_ peer: PeerOpener?, session: String, message: String, checked: inout Int) throws -> Bool {
            guard let body = peer?.body, let name = peer?.relay, let relay = SessionStory.identifier(.string(name)) else { return false }
            guard checked < 25 else { throw JobDoorFailure("The relay evidence exceeded the read limit.") }
            checked += 1
            let handle = try open(transcript(relay))
            defer { try? handle.close() }
            let size = try handle.seekToEnd()
            var toolID: String?
            var input: Fields?
            var matching = false
            var unreadable = false
            let scanned = try Self.scan(handle, before: size, budget: Self.rowWindow) { bytes, _ in
                guard let bytes, let row = try? JSONValue.parse(bytes).objectValue else {
                    unreadable = true
                    return true
                }
                guard SessionStory.identifier(row["sessionId"]) == relay, row["isSidechain"] != .bool(true),
                      let content = row["message"]?.objectValue?["content"] else { return true }
                switch row["type"]?.stringValue {
                case "user" where toolID == nil:
                    for block in content.arrayValue?.compactMap(\.objectValue) ?? [] where block["type"] == .string("tool_result") {
                        guard let id = block["tool_use_id"]?.nonblankString, let result = Relay.toolResult(row, id: id),
                              let evidence = Relay.delivery(result), evidence.id == message, evidence.state != "refused" else { continue }
                        toolID = id
                    }
                case "assistant":
                    guard let toolID,
                          let block = content.arrayValue?.compactMap(\.objectValue).first(where: { $0["id"] == .string(toolID) }),
                          block["type"] == .string("tool_use"), block["name"] == .string("SendMessage") else { return true }
                    input = block["input"]?.objectValue
                case "user":
                    guard let input, let words = Self.words(content), let payload = try? JSONValue.parse(Data(words.utf8)).objectValue,
                          payload["session_id"] == .string(session), let address = payload["address"]?.stringValue, address.hasPrefix("uds:"),
                          payload["message"]?.stringValue?.utf8.elementsEqual(body.utf8) == true else { return true }
                    matching = Relay(session: session, address: address, body: body).matches(input)
                    return !matching
                default: break
                }
                return true
            }
            if !matching, unreadable || scanned.before > 0 {
                throw JobDoorFailure("The relay transcript could not be checked through the send.")
            }
            return matching
        }

        func projects() throws -> [URL] {
            try FileManager.default.contentsOfDirectory(at: home.appendingPathComponent(".claude/projects", isDirectory: true),
                                                        includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        }

        func transcript(_ id: String, in folders: [URL]? = nil) throws -> URL {
            let places = try folders ?? projects()
            guard let file = places.lazy.map({ $0.appendingPathComponent(id + ".jsonl") }).first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
                throw JobRefusal("Claude Code has no saved transcript for session \(id). See claude.sessions.")
            }
            return file
        }

        func admit(_ place: URL) throws {
            guard MacControlSensitivePathFence.reason(forPath: place.path) == nil,
                  try !MacControlSensitivePathFence.isCredentialPath(place, dataRoot: root),
                  !connectorPathIsSensitiveData(place, dataRoot: root, turn: turn) else {
                throw JobRefusal("The Claude Code source resolves to a protected path.")
            }
        }

        func open(_ file: URL) throws -> FileHandle {
            try admit(file)
            return try FileSystemActions.openRegularReadHandle(file)
        }

        static func limit(_ input: Fields, defaultCount: Int, maximum: Int, reach: Reach) throws -> Int {
            let value = input["limit"]?.exactIntegerValue
            guard value ?? 1 >= 1 else { throw JobRefusal("Use a limit from 1 to \(maximum).") }
            return reach.rows(value, usual: defaultCount, most: maximum)
        }

        static func words(_ value: JSONValue?) -> String? {
            if let string = value?.stringValue { return string }
            guard let blocks = value?.arrayValue?.compactMap(\.objectValue),
                  !blocks.contains(where: { $0["type"] == .string("tool_result") }) else { return nil }
            return blocks.compactMap { block in
                block["type"] == .string("text") ? block["text"]?.stringValue : nil
            }.joined(separator: "\n")
        }

        private static let narration = Data([0x42, 0x09]) + Data("narration".utf8)

        static func narrated(_ value: JSONValue?) -> String? {
            let told = JSONValue.objectArray(value).compactMap { block -> String? in
                guard block["type"] == .string("thinking"), let words = block["thinking"]?.nonblankString,
                      let mark = block["signature"]?.stringValue.flatMap({ Data(base64Encoded: String($0.prefix(96))) }),
                      mark.range(of: narration) != nil else { return nil }
                return words
            }
            return told.isEmpty ? nil : told.joined(separator: "\n")
        }

        enum Row {
            case whole(Data)
            case head(Data)
        }

        static let headBytes = 1_200

        private static func scan(_ file: FileHandle, before: UInt64, budget: UInt64,
                                 visit: (Data?, UInt64) throws -> Bool) throws -> (before: UInt64, stopped: Bool) {
            try rows(file, before: before, budget: budget, limit: maxRow) { row, offset in
                if case .whole(let bytes) = row { try visit(bytes, offset) } else { try visit(nil, offset) }
            }
        }

        static func rows(_ file: FileHandle, before: UInt64, budget: UInt64, limit: Int,
                         visit: (Row, UInt64) throws -> Bool) throws -> (before: UInt64, stopped: Bool) {
            let lower = before - min(before, budget)
            var position = before
            var rowEnd = before
            var tail: [Data] = []
            var held = 0
            var front = Data()
            func row(_ head: Data) -> Row {
                guard held + head.count <= limit else { return .head(Data((head.prefix(headBytes) + front).prefix(headBytes))) }
                if tail.isEmpty { return .whole(Data(head)) }
                var whole = Data(capacity: held + head.count)
                whole.append(head)
                for part in tail.reversed() { whole.append(part) }
                return .whole(whole)
            }
            while position > lower {
                try Task.checkCancellation()
                let count = Int(min(position - lower, 256 * 1024))
                position -= UInt64(count)
                try file.seek(toOffset: position)
                guard let bytes = try file.read(upToCount: count), bytes.count == count else {
                    throw JobDoorFailure("The Claude Code transcript shortened during the read.")
                }
                var end = count
                while let delimiter = newline(in: bytes, before: end) {
                    let start = position + UInt64(delimiter + 1)
                    if rowEnd > start, try !visit(row(bytes[(delimiter + 1)..<end]), start) { return (start, true) }
                    rowEnd = start - 1
                    end = delimiter
                    tail = []
                    held = 0
                    front = Data()
                }
                if held + end <= limit { tail.append(bytes[..<end]) } else { tail = [] }
                front = Data((bytes[..<end].prefix(headBytes) + front).prefix(headBytes))
                held += end
            }
            if lower == 0 {
                if rowEnd > 0, try !visit(row(Data()), 0) { return (0, true) }
                return (0, false)
            }
            return (rowEnd < before ? rowEnd + 1 : before, false)
        }

        private static func newline(in bytes: Data, before end: Int) -> Int? {
            let span = bytes.span
            var index = end
            while index > 0 {
                index -= 1
                if span[index] == 10 { return index }
            }
            return nil
        }
    }
}
