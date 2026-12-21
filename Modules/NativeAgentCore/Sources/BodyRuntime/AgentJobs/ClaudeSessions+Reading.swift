import Darwin
import Dispatch
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ClaudeSessions+Reading.swift` | Read Claude desktop metadata, page transcripts and watch from a saved boundary, distinguishing matched relay activity from verified endings |

extension ClaudeSessions {
    struct Sources: Sendable {
        let home: URL
        let root: URL
        let turn: Turn

        private struct Saved {
            let id: String
            let cwd: String
            let title: String?
            let archived: Bool
            let updatedAt: Int64?
            let needsAction: Bool
        }

        private enum IndexEntry: Decodable {
            case desktop(String?)
            case session(Saved)

            private enum Key: String, CodingKey {
                case sessionId, cliSessionId, cwd, isArchived, title, lastActivityAt, postTurnSummary, needsAction = "needs_action"
            }

            init(from decoder: Decoder) throws {
                let row = try decoder.container(keyedBy: Key.self)
                let cli = try row.decodeIfPresent(String.self, forKey: .cliSessionId)
                if cli == nil, row.contains(.cliSessionId) {
                    self = .desktop(nil)
                    return
                }
                let cwd = try row.decode(String.self, forKey: .cwd)
                let archived = try row.decode(Bool.self, forKey: .isArchived)
                guard cwd.hasPrefix("/") else { throw JobDoorFailure("Invalid Claude Code session folder.") }
                guard let cli else {
                    self = .desktop(try row.decode(String.self, forKey: .sessionId))
                    return
                }
                guard let id = CodexSessions.identifier(.string(cli)) else { throw JobDoorFailure("Invalid Claude Code session ID.") }
                let title = try row.decodeIfPresent(JSONValue.self, forKey: .title)?.nonblankString
                let activity = try row.decodeIfPresent(JSONValue.self, forKey: .lastActivityAt)
                let needsAction = try? row.nestedContainer(keyedBy: Key.self, forKey: .postTurnSummary)
                    .decode(Bool.self, forKey: .needsAction)
                self = .session(Saved(id: id, cwd: cwd, title: title, archived: archived,
                                      updatedAt: ClaudeSessions.milliseconds(activity), needsAction: needsAction == true))
            }
        }

        private struct Catalog {
            var sessions: [String: Saved] = [:]
            var skipped = 0
            var unavailable = 0
        }

        @concurrent func list(_ input: Fields, live: LiveListing) async throws -> Fields {
            let limit = try Self.limit(input, defaultCount: 10, maximum: 25)
            let saved = try catalog()
            let archived = input["archived"] == .bool(true)
            let search = input["search"]?.nonblankString
            let ids = Set(live.sessions.keys).union(saved.sessions.keys)
            let rows = ids.compactMap { id -> (id: String, live: Bool, at: Int64?, row: Fields)? in
                let running = live.sessions[id], kept = saved.sessions[id]
                guard (kept?.archived ?? false) == archived else { return nil }
                let title = kept?.title ?? running?.name
                let cwd = running?.cwd ?? kept?.cwd
                let at = kept?.updatedAt ?? running?.startedAt
                if let search, ![title, running?.name, cwd, id].compactMap({ $0 })
                    .contains(where: { $0.localizedCaseInsensitiveContains(search) }) { return nil }
                let unloaded = running == nil && live.skipped == 0
                var row: Fields = ["session": .string(id), "title": title.map { .string(String($0.prefix(160))) } ?? .null,
                                   "cwd": cwd.map { .string(String($0.prefix(720))) } ?? .null,
                                   "updated_at": kept?.updatedAt.map(JSONValue.int) ?? .null,
                                   "state": .string(running?.status ?? (unloaded ? "not loaded" : "unknown")),
                                   "reachable": running != nil ? .bool(true) : (unloaded ? .bool(false) : .null)]
                if let name = running?.name { row["name"] = .string(String(name.prefix(160))) }
                if let startedAt = running?.startedAt { row["started_at"] = .int(startedAt) }
                if kept?.needsAction == true { row["needs_action"] = .bool(true) }
                return (id, running != nil, at, row)
            }.sorted { lhs, rhs in
                if lhs.live != rhs.live { return lhs.live }
                let left = lhs.at ?? Int64.min, right = rhs.at ?? Int64.min
                return left == right ? lhs.id < rhs.id : left > right
            }
            let start: Int
            if let cursor = input["cursor"] {
                guard let id = CodexSessions.identifier(cursor), let index = rows.firstIndex(where: { $0.id == id }) else {
                    throw JobRefusal("That cursor is no longer in this Claude session list. Read the first page with the same filters.")
                }
                start = index + 1
            } else { start = 0 }
            let page = rows.dropFirst(start).prefix(limit)
            let next = start + page.count < rows.count ? page.last?.id : nil
            return ["status": .string(live.skipped == 0 && saved.unavailable == 0 && saved.skipped == 0 ? "ok" : "partial"),
                    "effects": .string("none"), "sessions": .array(page.map { .object($0.row) }),
                    "archived": .bool(archived), "next_cursor": next.map(JSONValue.string) ?? .null,
                    "skipped_live_rows": .int(Int64(live.skipped)), "skipped_index_files": .int(Int64(saved.skipped)), "unavailable_index_folders": .int(Int64(saved.unavailable))]
        }

        private func catalog() throws -> Catalog {
            let index = home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions", isDirectory: true)
            var catalog = Catalog()
            func entries(_ directory: URL) -> [URL] {
                do {
                    guard try VerifiedPath.entryMetadata(directory).map({ $0.st_mode & S_IFMT == S_IFDIR }) == true else {
                        catalog.unavailable += 1
                        return []
                    }
                    return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                                       options: .skipsHiddenFiles)
                } catch {
                    catalog.unavailable += 1
                    return []
                }
            }
            let decoder = JSONDecoder()
            var examined = 0
            for account in entries(index) {
                try Task.checkCancellation()
                for org in entries(account) {
                    try Task.checkCancellation()
                    for file in entries(org) where file.lastPathComponent.hasPrefix("local_") && file.pathExtension == "json" {
                        try Task.checkCancellation()
                        examined += 1
                        guard examined <= 10_000 else {
                            catalog.unavailable += 1
                            return catalog
                        }
                        do {
                            let handle = try open(file)
                            defer { try? handle.close() }
                            guard let bytes = try handle.read(upToCount: 512 * 1024 + 1), bytes.count <= 512 * 1024 else {
                                throw JobDoorFailure("The Claude Code index row was empty or too large.")
                            }
                            switch try decoder.decode(IndexEntry.self, from: bytes) {
                            case .desktop(let local):
                                if let local, local != file.deletingPathExtension().lastPathComponent
                                    || CodexSessions.identifier(.string(String(local.dropFirst("local_".count)))) == nil {
                                    catalog.skipped += 1
                                }
                            case .session(let row):
                                if let previous = catalog.sessions[row.id],
                                   (previous.updatedAt ?? Int64.min) >= (row.updatedAt ?? Int64.min) { continue }
                                catalog.sessions[row.id] = row
                            }
                        } catch {
                            catalog.skipped += 1
                        }
                    }
                }
            }
            return catalog
        }

        @concurrent func address(_ session: Inbox) async throws -> String {
            try inboxState(session).address
        }

        private func inboxState(_ session: Inbox) throws -> (address: String, status: String?) {
            let registry = home.appendingPathComponent(".claude/sessions", isDirectory: true)
            let handle = try open(registry.appendingPathComponent("\(session.pid).json"))
            defer { try? handle.close() }
            guard let bytes = try handle.read(upToCount: 128 * 1024 + 1), bytes.count <= 128 * 1024,
                  let row = try JSONValue.parse(bytes).objectValue,
                  row["pid"]?.exactIntegerValue == session.pid, CodexSessions.identifier(row["sessionId"]) == session.id,
                  row["cwd"] == .string(session.cwd), ClaudeSessions.milliseconds(row["startedAt"]) == session.startedAt,
                  let path = row["messagingSocketPath"]?.stringValue, path.hasPrefix("/"),
                  path.rangeOfCharacter(from: .newlines.union(.controlCharacters)) == nil else {
                throw JobDoorFailure("Claude Code's inbox could not be tied to the discovered session.")
            }
            return ("uds:" + path, row["status"]?.stringValue)
        }

        private static let maxRow = 2 * 1024 * 1024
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
            let path = transcript(session.id, cwd: session.cwd)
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
                last = CodexSessions.identifier(row["uuid"])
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

        func watchReturn(_ session: Inbox) throws -> ReturnWatch {
            guard let pid = Int32(exactly: session.pid), kill(pid, 0) == 0 else {
                throw JobRefusal("The Claude Code session closed before it could be watched. Nothing was sent.")
            }
            let events = AsyncStream<ReturnWatch.Event>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let path = transcript(session.id, cwd: session.cwd)
            let registry = home.appendingPathComponent(".claude/sessions/\(session.pid).json")
            let watcher = FileChangeWatcher(paths: [path, registry], observing: nil, noFollow: true, onFailure: { _ in
                events.continuation.yield(.lostSource)
                events.continuation.finish()
            }, observed: { _, _ in events.continuation.yield(.changed) })
            guard watcher.isArmed else {
                watcher.cancel()
                throw JobRefusal("The Claude Code transcript could not be watched. Nothing was sent.")
            }
            let exit = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global(qos: .utility))
            exit.setEventHandler {
                events.continuation.yield(.closed)
                events.continuation.finish()
            }
            exit.resume()
            return ReturnWatch(events: events.stream) {
                events.continuation.finish()
                exit.cancel()
                watcher.cancel()
            }
        }

        @concurrent func finishedReply(job: String, watch: ReturnWatch?, from boundary: TranscriptBoundary, message: String?,
                                       relay: String) async throws -> AgentJobs.SendEnding? {
            let session = boundary.inbox
            let path = transcript(session.id, cwd: session.cwd)
            var cursor = boundary.offset
            var matched = false
            var queuedMatch = false
            var sawAssistantText = false
            var prior: (id: String, text: String)?
            var endingID: String?
            var tool: (id: String, request: JobPermissionRequest)?
            var lastTool: String?
            var assistant: String?
            var announced = try AgentJobStore(dataRoot: root).job(job).request
            var events = watch?.events.makeAsyncIterator()
            var event: ReturnWatch.Event = .changed
            var firstRead = true
            while true {
                try Task.checkCancellation()
                var reply: AgentJobs.SendEnding?
                let more = try scanNewRows(path, boundary: boundary, checkMarker: firstRead, from: &cursor) { row in
                    guard row["isSidechain"] != .bool(true) else { return true }
                    let role = row["type"]?.stringValue
                    let queued = role == "attachment" ? row["attachment"]?.objectValue : nil
                    let queuedCommand = queued?["type"] == .string("queued_command")
                    let origin = (queuedCommand ? queued?["origin"] : row["origin"])?.objectValue
                    let contents = row["message"]?.objectValue
                    if !matched {
                        guard origin?["kind"] == .string("peer"),
                              queued != nil || (role == "user" && contents?["role"] == .string("user")) else { return true }
                        let recorded = origin?["msg_id"] ?? row["msg_id"]
                        if let message, let recorded, recorded != .null {
                            matched = CodexSessions.identifier(recorded) == message
                        } else if origin?["name"] == .string(CLI.relayNamePrefix + relay), let body = origin?["body"]?.stringValue {
                            matched = SHA256Hex.of(utf8: body) == boundary.bodyDigest
                        }
                        if matched { queuedMatch = queuedCommand }
                        return true
                    }
                    func lostSight(at cause: String) throws -> AgentJobs.SendEnding {
                        try Task.checkCancellation()
                        let source = queuedMatch ? "queued" : "incoming"
                        let activity = sawAssistantText ? " Assistant text followed in the transcript." : ""
                        let detail = "Matched the \(source) Claude Code relay.\(activity) At \(cause), sight was lost before a verified ending."
                        return (.failed(detail + " The outcome is unknown. Nothing was resent."), nil)
                    }
                    if endingID != nil, role == "user" || role == "system" {
                        reply = (.finished, nil)
                        return false
                    }
                    if role == "user" {
                        if origin?["kind"] != .string("peer"), let text = Self.words(contents?["content"]),
                           ["[Request interrupted by user]", "[Request interrupted by user for tool use]"].contains(text) {
                            reply = (.stopped("The Claude Code turn was interrupted."), nil)
                            return false
                        }
                        guard origin?["kind"] != .string("peer"), let blocks = contents?["content"]?.arrayValue, !blocks.isEmpty,
                              blocks.allSatisfy({ $0.objectValue?["type"] == .string("tool_result") }) else {
                            reply = try lostSight(at: "another prompt or user event")
                            return false
                        }
                        for block in blocks {
                            guard let id = block.objectValue?["tool_use_id"]?.nonblankString else { continue }
                            if tool?.id == id { tool = nil }
                            if lastTool == id { lastTool = nil }
                        }
                        return true
                    }
                    if role == "system", let subtype = row["subtype"]?.stringValue,
                       ["turn_duration", "compact_boundary"].contains(subtype) {
                        reply = try lostSight(at: subtype == "compact_boundary" ? "transcript compaction" : "the turn duration marker")
                        return false
                    }
                    guard row["isMeta"] != .bool(true), role == "assistant",
                          let contents, contents["role"] == .string("assistant") else { return true }
                    let words = Self.words(contents["content"]).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
                    let id = contents["id"]?.nonblankString
                    assistant = id ?? row["uuid"]?.nonblankString
                    if let endingID {
                        if id != endingID || words != nil {
                            reply = (.finished, id == endingID ? words : nil)
                            return false
                        }
                        return true
                    }
                    let blocks = contents["content"]?.arrayValue?.compactMap(\.objectValue) ?? []
                    if contents["stop_reason"] == .string("end_turn") {
                        if let text = words ?? (prior?.id == id ? prior?.text : nil) {
                            reply = (.finished, text)
                            return false
                        }
                        guard let id else { reply = (.finished, nil); return false }
                        endingID = id
                        return true
                    }
                    for block in blocks where block["type"] == .string("tool_use") {
                        guard let key = block["id"]?.nonblankString else { continue }
                        lastTool = key
                        let name = block["name"]?.stringValue
                        guard name == "AskUserQuestion" || name == "ExitPlanMode" else { continue }
                        let questions = block["input"]?.objectValue?["questions"]?.arrayValue?.compactMap { $0.objectValue?["question"]?.nonblankString }
                        let text = questions.flatMap { try? ProviderToolResultPage.redactedText($0.joined(separator: "\n")) }
                        tool = (key, .init(id: SHA256Hex.of(utf8: key),
                            title: name == "ExitPlanMode" ? "Waiting for plan approval in Claude Code." : "Waiting for input in Claude Code.",
                            subject: text.map { String($0.prefix(800)) }))
                    }
                    if words != nil { sawAssistantText = true }
                    if let id, let words { prior = (id, words) }
                    return true
                }
                firstRead = false
                if let reply { return reply }
                if more { continue }
                if endingID != nil { return (.finished, nil) }
                guard case .changed = event, watch != nil, let current = try? inboxState(session),
                      SHA256Hex.of(utf8: current.address) == boundary.addressDigest else { return nil }
                if matched {
                    var waiting = tool?.request
                    if waiting == nil, current.status == "waiting", let lastTool = lastTool ?? assistant {
                        waiting = .init(id: SHA256Hex.of(utf8: lastTool), title: "Waiting for input in Claude Code.", subject: nil)
                    }
                    if waiting != announced {
                        try await AgentJobs.liveProgress(job, root: root, waiting: waiting)
                        announced = waiting
                    }
                }
                guard let next = await events?.next() else { return nil }
                event = next
            }
        }

        private func scanNewRows(_ path: URL, boundary: TranscriptBoundary, checkMarker: Bool, from offset: inout UInt64,
                                 visit: (Fields) throws -> Bool) throws -> Bool {
            let file = try open(path)
            defer { try? file.close() }
            var identity = stat()
            guard unsafe fstat(file.fileDescriptor, &identity) == 0, identity.st_dev == boundary.device,
                  identity.st_ino == boundary.inode else {
                throw JobDoorFailure("The Claude Code transcript was replaced during the return watch.")
            }
            if checkMarker, try Self.marker(file, at: offset) != boundary.marker {
                throw JobDoorFailure("The Claude Code transcript boundary changed.")
            }
            let size = try file.seekToEnd()
            guard size >= offset else { throw JobDoorFailure("The Claude Code transcript shortened before the checked boundary.") }
            let startOffset = offset
            let end = offset + min(size - offset, 24 * 1024 * 1024)
            try file.seek(toOffset: offset)
            var position = offset
            var row: Data? = Data()
            while position < end {
                try Task.checkCancellation()
                let count = Int(min(end - position, 64 * 1024))
                guard let bytes = try file.read(upToCount: count), bytes.count == count else {
                    throw JobDoorFailure("The Claude Code transcript shortened during the read.")
                }
                var start = bytes.startIndex
                while let delimiter = bytes[start...].firstIndex(of: 10) {
                    guard let prefix = row, prefix.count + delimiter - start <= Self.maxRow,
                          let fields = try? JSONValue.parse(prefix + bytes[start..<delimiter]).objectValue,
                          fields["type"]?.nonblankString != nil else {
                        throw JobDoorFailure("An unreadable Claude Code transcript row interrupted the return watch.")
                    }
                    if try !visit(fields) { return false }
                    offset = position + UInt64(delimiter + 1)
                    start = delimiter + 1
                    row = Data()
                }
                if let fragment = row, fragment.count + bytes.count - start <= Self.maxRow {
                    row = fragment + bytes[start...]
                } else { row = nil }
                position += UInt64(count)
            }
            if end == size {
                guard offset > startOffset else { return false }
                return try file.seekToEnd() > size
            }
            guard offset > startOffset else { throw JobDoorFailure("The Claude Code transcript has no readable row in the watch window.") }
            return true
        }

        @concurrent func read(_ id: String, input: Fields, live: Live?) async throws -> Fields {
            let limit = try Self.limit(input, defaultCount: 6, maximum: 10)
            let after = input["after"]?.stringValue
            if input["after"] != nil, after != "start", CodexSessions.identifier(input["after"]) == nil {
                throw JobRefusal("Use a row UUID, message ID, or the after value from claude.send.")
            }
            let anchor = CodexSessions.identifier(input["after"])
            let cwd: String
            if let live { cwd = live.cwd }
            else {
                let saved = try catalog()
                guard let row = saved.sessions[id] else {
                    throw JobRefusal("No matching Claude Code session was found in the checked index. See claude.sessions.")
                }
                cwd = row.cwd
            }
            let file = try open(transcript(id, cwd: cwd))
            defer { try? file.close() }
            let size = try file.seekToEnd()
            let before: UInt64
            if let cursor = input["cursor"] {
                let parts = cursor.stringValue?.split(separator: ":", maxSplits: 1)
                guard let parts, parts.count == 2, parts[0] == id, let offset = UInt64(parts[1]), offset > 0, offset < size else {
                    throw JobRefusal("Use next_cursor from a read of this Claude Code session.")
                }
                try file.seek(toOffset: offset - 1)
                guard try file.read(upToCount: 1) == Data([10]) else {
                    throw JobRefusal("Use next_cursor from a read of this Claude Code session.")
                }
                before = offset
            } else { before = size }

            var messages: [Fields] = []
            var characters = 0
            var offsetAfterMessages = before
            var next: UInt64?
            var found = after == nil
            var answered = false
            var skipped = 0
            var checkedRelays = 0
            var unavailableRelays = 0
            let scanned = try Self.scan(file, before: after == nil ? before : size,
                                        budget: after == nil ? Self.rowWindow : 24 * 1024 * 1024) { bytes, offset in
                guard let bytes, let row = try? JSONValue.parse(bytes).objectValue else {
                    skipped += 1
                    return true
                }
                let uuid = CodexSessions.identifier(row["uuid"])
                if let anchor {
                    do {
                        let queued = row["type"] == .string("attachment") ? row["attachment"]?.objectValue : nil
                        let origin = (queued?["type"] == .string("queued_command") ? queued?["origin"] : row["origin"])?.objectValue
                        let recorded = origin?["kind"] == .string("peer") && row["isSidechain"] != .bool(true)
                            ? CodexSessions.identifier(origin?["msg_id"] ?? row["msg_id"]) : nil
                        if try uuid == anchor || recorded == anchor
                            || (recorded == nil && matchesRelay(row, session: id, message: anchor, checked: &checkedRelays)) {
                            found = true
                            return false
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        unavailableRelays += 1
                    }
                }
                guard row["isMeta"] != .bool(true), row["isSidechain"] != .bool(true),
                      let role = row["type"]?.stringValue, role == "user" || role == "assistant",
                      let message = row["message"]?.objectValue, message["role"] == .string(role) else { return true }
                let ended = role == "assistant" && message["stop_reason"] == .string("end_turn")
                answered = answered || ended
                guard offset < before, let uuid, let words = Self.words(message["content"]), !words.isEmpty else { return true }
                if messages.count < limit, characters < 6000 {
                    let text = String(words.prefix(min(2400, 6000 - characters)))
                    characters += text.count
                    messages.append(["uuid": .string(uuid), "role": .string(role), "text": .string(text),
                                     "clipped": .bool(text.count < words.count), "end_turn": .bool(ended)])
                } else {
                    if next == nil { next = offsetAfterMessages }
                    return after != nil
                }
                offsetAfterMessages = offset
                return true
            }
            if after == "start" { found = scanned.before == 0 }
            if next == nil, !scanned.stopped, scanned.before > 0, scanned.before < before { next = scanned.before }
            if !found { next = nil }
            let cursor = next.flatMap { $0 > 0 ? "\(id):\($0)" : nil }
            let stalled = !scanned.stopped && scanned.before == before && before > 0
            let complete = found && skipped == 0 && unavailableRelays == 0 && !stalled
            var result: Fields = ["status": .string(complete ? "ok" : "partial"), "effects": .string("none"),
                                  "messages": .array(found ? messages.reversed().map(JSONValue.object) : []),
                                  "next_cursor": cursor.map(JSONValue.string) ?? .null, "skipped_rows": .int(Int64(skipped))]
            if after != nil {
                result["after_found"] = .bool(found)
                result["answered"] = found && (answered || complete) ? .bool(answered) : .null
                if !found { result["detail"] = .string("The after marker was not found in the checked transcript window.") }
                if unavailableRelays > 0 { result["unavailable_relay_evidence"] = .int(Int64(unavailableRelays)) }
            } else if stalled {
                result["detail"] = .string("The next transcript row extends beyond the checked window.")
            }
            return result
        }

        private func matchesRelay(_ row: Fields, session: String, message: String, checked: inout Int) throws -> Bool {
            let preface = Relay.preface + "\n"
            guard row["type"] == .string("user"), row["isSidechain"] != .bool(true),
                  let origin = row["origin"]?.objectValue, origin["kind"] == .string("peer"),
                  let body = origin["body"]?.stringValue, body.hasPrefix(preface),
                  let name = origin["name"]?.stringValue, name.hasPrefix(CLI.relayNamePrefix),
                  let relay = CodexSessions.identifier(.string(String(name.dropFirst(CLI.relayNamePrefix.count)))) else { return false }
            guard checked < 25 else { throw JobDoorFailure("The relay evidence exceeded the read limit.") }
            checked += 1
            let handle = try open(transcript(relay, cwd: CLI.directory.path))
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
                guard CodexSessions.identifier(row["sessionId"]) == relay, row["isSidechain"] != .bool(true),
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
                    matching = Relay(session: session, address: address, text: String(body.dropFirst(preface.count))).matches(input)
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

        private func transcript(_ id: String, cwd: String) -> URL {
            home.appendingPathComponent(".claude/projects", isDirectory: true)
                .appendingPathComponent(cwd.replacingOccurrences(of: "[^a-zA-Z0-9-]", with: "-", options: .regularExpression), isDirectory: true)
                .appendingPathComponent(id + ".jsonl")
        }

        private func open(_ file: URL) throws -> FileHandle {
            guard MacControlSensitivePathFence.reason(forPath: file.path) == nil,
                  try !MacControlSensitivePathFence.isCredentialPath(file, dataRoot: root),
                  !connectorPathIsSensitiveData(file, dataRoot: root, turn: turn) else {
                throw JobRefusal("The Claude Code source resolves to a protected path.")
            }
            return try FileSystemActions.openRegularReadHandle(file)
        }

        private static func limit(_ input: Fields, defaultCount: Int, maximum: Int) throws -> Int {
            let value = input["limit"]?.exactIntegerValue ?? defaultCount
            guard value >= 1 else { throw JobRefusal("Use a limit from 1 to \(maximum).") }
            return min(value, maximum)
        }

        private static func words(_ value: JSONValue?) -> String? {
            if let string = value?.stringValue { return string }
            guard let blocks = value?.arrayValue?.compactMap(\.objectValue),
                  !blocks.contains(where: { $0["type"] == .string("tool_result") }) else { return nil }
            return blocks.compactMap { block in
                block["type"] == .string("text") ? block["text"]?.stringValue : nil
            }.joined(separator: "\n")
        }

        private static func scan(_ file: FileHandle, before: UInt64, budget: UInt64,
                                 visit: (Data?, UInt64) throws -> Bool) throws -> (before: UInt64, stopped: Bool) {
            let lower = before - min(before, budget)
            var position = before
            var rowEnd = before
            var fragment: Data? = Data()
            while position > lower {
                try Task.checkCancellation()
                let count = Int(min(position - lower, 64 * 1024))
                position -= UInt64(count)
                try file.seek(toOffset: position)
                guard let bytes = try file.read(upToCount: count), bytes.count == count else {
                    throw JobDoorFailure("The Claude Code transcript shortened during the read.")
                }
                var end = bytes.endIndex
                while let delimiter = bytes[..<end].lastIndex(of: 10) {
                    let start = position + UInt64(delimiter + 1)
                    if rowEnd > start {
                        let row = fragment.flatMap { tail -> Data? in
                            guard end - delimiter - 1 + tail.count <= maxRow else { return nil }
                            return Data(bytes[(delimiter + 1)..<end]) + tail
                        }
                        if try !visit(row, start) { return (start, true) }
                    }
                    rowEnd = start - 1
                    end = delimiter
                    fragment = Data()
                }
                fragment = fragment.flatMap { tail -> Data? in
                    end + tail.count <= maxRow ? Data(bytes[..<end]) + tail : nil
                }
            }
            if lower == 0 {
                if rowEnd > 0, try !visit(fragment, 0) { return (0, true) }
                return (0, false)
            }
            return (rowEnd < before ? rowEnd + 1 : before, false)
        }
    }
}
