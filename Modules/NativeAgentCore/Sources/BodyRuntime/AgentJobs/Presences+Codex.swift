import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `Presences+Codex.swift` | Which Codex threads a running Codex holds open, asked of every process only when a holder may have changed and of the known holders otherwise; where each stands, from the turn marks in its own rollout file read onward from where the last read stopped, with its saved name; and how the last one that closed ended |

extension Presences {
    struct CodexLook: Sendable {
        private struct Rollout: Sendable {
            let folder: String?
            let launcher: String?
            var exchange = Presence.Exchange()
            var stamp: SnapshotTailOpLog.FileStamp?
            var read: UInt64 = 0
            var running = false
            var ended: SessionStory.Ending?
            var since: Date?
            var question: String?
            var closing: String?
            var why: String?
            var request: String?
            var progress: String?
            var moved: Date?

            var standing: SessionStory.Standing {
                if running { return .working }
                switch ended {
                case .failed?: return why == "usage_limit_exceeded" ? .resting : .failed
                case .answered?: return question == nil ? .idle : .waiting
                case .some: return .idle
                case nil: return .unknown
                }
            }

            mutating func take(_ row: [String: JSONValue]) {
                guard let event = row["payload"]?.objectValue else { return }
                let at = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(row["timestamp"]?.stringValue)
                switch event["type"]?.stringValue {
                case "task_started"?:
                    exchange = .init(id: SessionStory.identifier(event["turn_id"]), askedAt: at, writtenAt: exchange.writtenAt)
                    (request, progress, moved) = (nil, nil, at)
                    (running, ended, since, question, closing, why) = (true, nil, at, nil, nil, nil)
                case "task_complete"?:
                    if let id = event["turn_id"]?.stringValue, let current = exchange.id, id != current { return }
                    if exchange.id == nil { exchange.id = SessionStory.identifier(event["turn_id"]) }
                    exchange.endedAt = at
                    let error = event["error"]?.objectValue
                    (running, ended, since) = (false, error == nil ? .answered : .failed, at)
                    if error != nil { question = nil } else { exchange.question = question }
                    moved = at
                    closing = Presence.kept(event["last_agent_message"]?.stringValue)
                    if error == nil { exchange.lastWords(event["last_agent_message"]?.stringValue) }
                    why = Presence.kept(error?["codex_error_info"]?.stringValue ?? error?["message"]?.stringValue, 300)
                case "turn_aborted"?:
                    if let id = event["turn_id"]?.stringValue, let current = exchange.id, id != current { return }
                    if exchange.id == nil { exchange.id = SessionStory.identifier(event["turn_id"]) }
                    exchange.endedAt = at
                    moved = at
                    (running, ended, since, question) = (false, .stopped, at, nil)
                default:
                    guard let item = event["item"]?.objectValue else { return }
                    switch item["type"]?.stringValue {
                    case "UserMessage"?:
                        if request == nil { exchange.client = SessionStory.identifier(item["client_id"]) }
                        question = nil
                        let words = SessionWords(content: item["content"])
                        if !words.isEmpty {
                            request = Presence.kept(words.line.text, 1_200)
                            moved = at
                            if !words.command, !words.text.isEmpty, let at { exchange.writtenAt = at }
                        }
                    case "AgentMessage"?:
                        exchange.reply = item["id"]?.nonblankString
                        let parts = JSONValue.objectArray(item["content"]).compactMap { $0["text"]?.nonblankString }
                        if !parts.isEmpty { progress = Presence.kept(parts.joined(separator: " "), 480); moved = at }
                    default: break
                    }
                    let asked = JSONValue.objectArray(item["questions"]).compactMap { $0["title"]?.nonblankString }
                    if !asked.isEmpty { question = Presence.kept(asked.joined(separator: "\n")) }
                }
            }
        }

        private(set) var presences: [Presence] = []
        private(set) var saved: [Presence] = []
        private var sweepChanged = true
        private(set) var sessions: URL?
        private var standings: [String: SessionStory.Standing] = [:]
        private(set) var holders: [String: ContactCaller] = [:]
        private var swept = false
        private var unreadable = 0
        private var files: [String: Date] = [:]
        private var locks: SnapshotTailOpLog.FileStamp?
        private var open: [String: Rollout] = [:]
        private var closed: [String: Rollout] = [:]
        private var titles: (stamp: SnapshotTailOpLog.FileStamp?, names: [String: String]) = (nil, [:])

        func standing(_ id: String, path: String?) -> SessionStory.Standing {
            if let known = standings[id] { return known }
            guard swept, let sessions, path?.hasPrefix(sessions.path + "/") == true else { return .unknown }
            return .closed
        }

        func transcript(_ id: String) -> URL? {
            holders.keys.first { Self.thread($0) == id }.map { URL(fileURLWithPath: $0) }
        }

        func stand(of id: String) -> Stand? {
            switch standings[id] {
            case .working?: .running(nil)
            case .unknown?: nil
            default: files.first { $0.key.hasSuffix(id + ".jsonl") }.map { .stopped($0.value) }
            }
        }

        var isWhole: Bool { swept && unreadable == 0 }
        var followed: Set<String> { Set(holders.keys) }

        static func home(_ contact: AgentPeerContact) throws -> URL {
            URL(fileURLWithPath: try JobDoors.recipe(contact).row.expandedConfigPath).deletingLastPathComponent()
        }

        static func folders(_ home: URL) -> [URL] {
            [home.appendingPathComponent("sessions", isDirectory: true), home.appendingPathComponent("thread-writer-locks", isDirectory: true)]
        }

        static func index(_ home: URL) -> URL { home.appendingPathComponent("session_index.jsonl") }

        @concurrent func holding(in home: URL, moved: Bool) async throws -> CodexLook {
            let folder = Self.folders(home)[0]
            guard folder == sessions else {
                var next = CodexLook()
                next.sessions = folder
                return try await next.holding(in: home, moved: true)
            }
            let same = try stillHeld()
            guard moved || !same else { return self }
            let locks = SnapshotTailOpLog.fileStamp(Self.folders(home)[1]), files = Self.files(in: folder)
            func free(_ all: [String: Date]) -> [String: Date] { all.filter { holders[$0.key] == nil } }
            if same, let locks, locks == self.locks, free(files) == free(self.files) { return self }
            var next = self
            let writers = ProcessDescriptors.writers(Array(files.keys))
            next.sweepChanged = true
            next.holders = try writers.held.compactMapValues { try ContactCaller.running($0) }
            (next.locks, next.files, next.swept) = (locks, files, writers.complete)
            return next
        }

        private func stillHeld() throws -> Bool {
            guard swept else { return false }
            let asked = ProcessDescriptors.writers(Array(holders.keys), among: Set(holders.values.map(\.pid)).sorted())
            return try holders.isEmpty || asked.complete && asked.held.compactMapValues { try ContactCaller.running($0) } == holders
        }

        @concurrent func reading(for contact: AgentPeerContact, in home: URL) async -> CodexLook {
            var next = self
            (next.presences, next.standings, next.open, next.unreadable) = ([], [:], [:], 0)
            next.names(Self.index(home))
            let reuse = swept && !sweepChanged && next.titles.stamp == titles.stamp
            for (path, process) in holders {
                guard let id = Self.thread(path) else { continue }
                let known = open[path] ?? closed[path]
                guard let rollout = try? Self.rollout(path, from: known) else {
                    next.open[path] = known
                    next.standings[id] = .unknown
                    next.unreadable += 1
                    next.presences.append(Presence(peer: contact.id, name: contact.name, session: id, title: Presence.kept(next.titles.names[id], 480),
                                                   folder: known?.folder, standing: .unknown, known: .recorded(.codex),
                                                   process: process, launcher: known?.launcher))
                    continue
                }
                next.open[path] = rollout
                next.standings[id] = rollout.standing
                next.presences.append(next.presence(rollout, id: id, contact: contact, standing: rollout.standing, process: process))
            }
            if reuse {
                next.presences += presences.filter { !$0.isOpen }
                return next
            }
            (next.saved, next.closed) = ([], [:])
            guard swept else { return next }
            next.sweepChanged = false
            for (path, moved) in files where holders[path] == nil {
                guard let id = Self.thread(path) else { continue }
                guard let rollout = try? Self.rollout(path, from: closed[path] ?? open[path], closed: true) else {
                    next.unreadable += 1
                    next.sweepChanged = true
                    continue
                }
                next.closed[path] = rollout
                var last = next.presence(rollout, id: id, contact: contact, standing: .closed, process: nil)
                last.since = rollout.since ?? moved
                if rollout.running { last.stopped = moved; last.ended = .unrecorded }
                next.saved.append(last)
            }
            if next.isWhole, !next.presences.contains(where: { $0.launcher == nil }),
               let index = next.saved.indices.filter({ next.saved[$0].launcher == nil }).max(by: { (next.saved[$0].since ?? .distantPast) < (next.saved[$1].since ?? .distantPast) }) {
                next.presences.append(next.saved.remove(at: index))
            }
            return next
        }

        private func presence(_ rollout: Rollout, id: String, contact: AgentPeerContact, standing: SessionStory.Standing,
                              process: ContactCaller?) -> Presence {
            Presence(peer: contact.id, name: contact.name, session: id, title: Presence.kept(titles.names[id], 480), folder: rollout.folder, standing: standing,
                     since: rollout.since, stopped: rollout.running ? nil : rollout.since,
                     question: standing == .waiting ? rollout.question : nil, closing: rollout.closing,
                     ended: rollout.ended, why: rollout.why, known: .recorded(.codex), process: process,
                     request: rollout.request, progress: rollout.closing ?? rollout.progress, moved: rollout.moved, exchange: rollout.exchange, launcher: rollout.launcher)
        }

        private mutating func names(_ file: URL) {
            let stamp = SnapshotTailOpLog.fileStamp(file)
            guard stamp == nil || stamp != titles.stamp else { return }
            var names: [String: String] = [:]
            for line in ((try? Data(contentsOf: file)) ?? Data()).split(separator: 10) {
                guard let row = try? JSONValue.parse(Data(line)).objectValue, let id = SessionStory.identifier(row["id"]) else { continue }
                names[id] = row["thread_name"]?.nonblankString
            }
            titles = (stamp, names)
        }

        private static func thread(_ path: String) -> String? {
            SessionStory.identifier(.string(String(path.dropLast(".jsonl".count).suffix(36))))
        }

        private static func files(in folder: URL) -> [String: Date] {
            let keys: [URLResourceKey] = [.contentModificationDateKey]
            guard let found = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: .skipsHiddenFiles) else { return [:] }
            var files: [String: Date] = [:]
            for case let file as URL in found where file.pathExtension == "jsonl" && file.lastPathComponent.hasPrefix("rollout-") {
                files[file.path] = (try? file.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantPast
            }
            return files
        }

        private static func opened(_ file: FileHandle) throws -> Rollout {
            try file.seek(toOffset: 0)
            var line = Data()
            while line.count < ClaudeSessions.Sources.maxRow, let bytes = try file.read(upToCount: 32 * 1024), !bytes.isEmpty {
                if let end = bytes.firstIndex(of: 10) { line.append(bytes[..<end]); break }
                line.append(bytes)
            }
            guard let meta = try JSONValue.parse(line).objectValue?["payload"]?.objectValue else {
                throw JobDoorFailure("A Codex rollout does not begin with its thread.")
            }
            let child = meta["thread_source"] == .string("subagent") || meta["source"]?.objectValue != nil
            let parent = SessionStory.identifier(meta["parent_thread_id"])
            let program = ["exec", "mcp"].first { meta["source"] == .string($0) }
            let launcher = parent ?? (child ? "subagent" : program)
            return Rollout(folder: meta["cwd"]?.nonblankString, launcher: launcher)
        }

        private static func rollout(_ path: String, from known: Rollout?, closed: Bool = false) throws -> Rollout {
            let stamp = SnapshotTailOpLog.fileStamp(path: path)
            if let known, let stamp, known.stamp == stamp, closed || known.read != 0 {
                if closed, known.launcher != nil { return Rollout(folder: known.folder, launcher: known.launcher, stamp: stamp) }
                return known
            }
            let file = try FileSystemActions.openRegularReadHandle(URL(fileURLWithPath: path))
            defer { try? file.close() }
            let size = try file.seekToEnd()
            var rollout: Rollout
            if let known, known.read > 0, known.read < size,
               case let .present(device, inode, priorSize, _, _, _, _)? = known.stamp,
               case let .present(currentDevice, currentInode, currentSize, _, _, _, _)? = stamp,
               device == currentDevice, inode == currentInode, currentSize > priorSize {
                rollout = known
            } else {
                rollout = try opened(file)
            }
            rollout.stamp = stamp
            if closed, rollout.launcher != nil {
                return Rollout(folder: rollout.folder, launcher: rollout.launcher, stamp: stamp)
            }
            guard size > rollout.read else { return rollout }
            try file.seek(toOffset: size - 1)
            var reach = try file.read(upToCount: 1) == Data([10]) ? size : nil
            var events: [[String: JSONValue]] = []
            _ = try ClaudeSessions.Sources.rows(file, before: size, budget: size - (rollout.read == 0 ? 0 : rollout.read - 1),
                                                limit: ClaudeSessions.Sources.maxRow) { row, offset in
                guard reach != nil else {
                    reach = offset
                    return true
                }
                guard case .whole(let bytes) = row, let starts = marks(bytes), let event = try? JSONValue.parse(bytes).objectValue else { return true }
                events.append(event)
                return !starts
            }
            for event in events.reversed() { rollout.take(event) }
            rollout.read = reach ?? size
            return rollout
        }

        private static let event = Array(#""type":"event_msg""#.utf8)
        private static let started = Array(#""type":"task_started""#.utf8)
        private static let settled = [#""type":"task_complete""#, #""type":"turn_aborted""#].map { Array($0.utf8) }
        private static let completed = Array(#""type":"item_completed""#.utf8)
        private static let asked = Array(#""questions":["#.utf8)
        private static let messages = [#""type":"UserMessage""#, #""type":"AgentMessage""#].map { Array($0.utf8) }

        private static func marks(_ row: Data) -> Bool? {
            func has(_ needle: [UInt8], _ within: Int = 240) -> Bool { ClaudeSessions.Sources.holds(needle, in: row, within: within) != nil }
            guard has(event) else { return nil }
            if has(started) { return true }
            if settled.contains(where: { has($0) }) { return false }
            guard has(completed) else { return nil }
            return messages.contains(where: { has($0, 512) }) || has(asked, .max) ? false : nil
        }
    }
}
